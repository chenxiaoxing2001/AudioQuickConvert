// Native LibTorch inference for Inst v2 and Aufr33/ViperX Karaoke.
// The input archive is never unpickled. Read only indexed FP32 or FP16 tensors after SHA-256 verification.
#include <ATen/ATen.h>
#include <ATen/Parallel.h>
#include <c10/core/InferenceMode.h>
#include <CommonCrypto/CommonDigest.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include "InstV2.h"
namespace Karaoke {
#include "Karaoke.h"
}
#include "InstMetal.hpp"

struct Checkpoint {
    const char *data;
    size_t size;
    bool compact;
    Checkpoint(const char *path,bool harmony){
        int fd=open(path,O_RDONLY);
        require(fd>=0,"无法读取模型文件");
        struct stat st{};
        if(fstat(fd,&st)!=0){close(fd);throw std::runtime_error("无法读取模型信息");}
        compact=st.st_size==(harmony ? 456405832:787039240);
        if(!compact && st.st_size!=(harmony ? 913096801:1574477088)){close(fd);throw std::runtime_error("模型文件大小不匹配");}
        size=st.st_size;
        data=static_cast<const char*>(mmap(nullptr,size,PROT_READ,MAP_PRIVATE,fd,0));
        close(fd);
        require(data!=MAP_FAILED,"无法映射模型文件");
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(data,static_cast<CC_LONG>(size),digest);
        char hex[65];
        for(int i=0;i<32;++i)snprintf(hex+2*i,3,"%02x",digest[i]);
        const char *expected=harmony ? Karaoke::checkpointHash:checkpointHash;
        if(compact)expected=harmony
            ? "69fff3f97407e33beac97ca4ea3eb322ad9f17964e227acc59292d205bad9a32"
            : "d6cab136c6da6e7ee0c1b2c556e0eb0027538bec7ea3c89a54929bbea48a27f2";
        if(strcmp(hex,expected)!=0){
            munmap(const_cast<char*>(data),size);
            throw std::runtime_error("模型校验失败，请检查模型权重");
        }
    }
    ~Checkpoint(){munmap(const_cast<char*>(data),size);}
};

class InstV2 {
    using T=at::Tensor;
    using V=std::vector<T>;
    at::Device device;
    at::ScalarType precision;
    V w;
    std::unique_ptr<InstMetal> metal;
    // Two shared rotary tensors, eleven tensors per transformer, then
    // 60 band projections and 60 independent mask estimators.
    const int layers,depth,bandBase,headBase,stride;
    int start[60],width[60];
    T norm(T x,int k){
        if(metal)return k<bandBase ? metal->normalize(x,w[k]):metal->bandNorm(x,w[k]);
        auto a=x.to(at::kFloat);
        auto len=at::sqrt((a*a).sum(-1,true)).clamp_min_(1e-12);
        return ((a/len)*std::sqrt(double(x.size(-1)))*w[k].to(at::kFloat)).to(precision);
    }
    T project(T x,int k,bool bias=true){
        auto weight=w[k].view({-1,x.size(-1)});
        if(metal && x.dim()==3){
            auto flat=x.view({-1,x.size(-1)});
            auto y=bias ? at::addmm(w[k+1],flat,weight.t()):at::mm(flat,weight.t());
            return y.view({x.size(0),x.size(1),-1});
        }
        return bias ? at::linear(x,weight,w[k+1]):at::linear(x,weight);
    }
    T rotary(T x,const T& cs,const T& sn){
        auto r=x.reshape({x.size(0),x.size(1),-1,32,2});
        auto a=r.select(-1,0),b=r.select(-1,1);
        return at::stack({a*cs-b*sn,b*cs+a*sn},-1).flatten(-2).transpose(1,2);
    }
    T transformer(T x,int layer,const T& cs,const T& sn){
        const int k=layer==0 ? 1:2+layer*11;
        auto a=norm(x,k);
        auto projected=project(a,k+1,false);
        if(metal){
            auto gated=metal->attention(projected,cs,sn,w[k+3]);
            x=x+project(gated,k+4,false);
            x=x+project(at::gelu(project(norm(x,k+5),k+6)),k+8);
            return metal->normalize(x,w[k+10],true);
        }
        T q,key,gates;
        if(fast){
            auto pair=rotary(projected.narrow(-1,0,1024),cs,sn);
            q=pair.narrow(1,0,8);
            key=pair.narrow(1,8,8);
            gates=projected.narrow(-1,1536,8)+w[k+3];
        }else{
            q=rotary(projected.narrow(-1,0,512),cs,sn);
            key=rotary(projected.narrow(-1,512,512),cs,sn);
            gates=project(a,k+2);
        }
        auto v=projected.narrow(-1,1024,512).reshape({x.size(0),x.size(1),8,64}).transpose(1,2);
        auto attn=at::scaled_dot_product_attention(q.contiguous(),key.contiguous(),v.contiguous()).transpose(1,2);
        auto gated=attn*at::sigmoid(gates).unsqueeze(-1);
        x=x+project(gated.flatten(-2),k+4,false);
        x=x+project(at::gelu(project(norm(x,k+5),k+6)),k+8);
        return norm(x,k+10);
    }
    // Matrix batches use each band's own weights. Only the last layer has
    // variable width, so keep that projection separate to avoid padded work.
    static constexpr int groupSize=10;
    struct Group {T matrix[3],bias[3];};
    Group grouped[60/groupSize];
    bool fast;
    T cs[2],sn[2];
    // Q, K, V and the eight attention gates use the same normalized input.
    // Pack their rows once, preserving the original per-head gate bias.
    void packAttention(){
        for(int layer=0;layer<layers;layer++){
            int k=layer==0 ? 1:2+layer*11;
            w[k+1]=at::cat({w[k+1],w[k+2]});
            w[k+2]=T();
            for(int index:{k,k+5,k+10})w[index]=w[index].to(at::kFloat);
        }
    }
    void packHeads(){
        for(int first=0;first<60;first+=groupSize){
            auto& group=grouped[first/groupSize];
            for(int j=0;j<depth;j++){
                V weights,biases;
                for(int i=first;i<first+groupSize;i++){
                    int k=headBase+i*stride+j*2;
                    weights.push_back(w[k].view({1536,-1}).t());
                    biases.push_back(w[k+1]);
                }
                group.matrix[j]=at::stack(weights).to(device,precision);
                group.bias[j]=at::stack(biases).unsqueeze(1).to(device,precision);
                for(int i=first;i<first+groupSize;i++){
                    int k=headBase+i*stride+j*2;
                    w[k]=T();w[k+1]=T();
                }
            }
        }
    }
    V estimate(T x){
        V estimates;
        estimates.reserve(60);
        auto finish=[&](T y,int i){
            auto parts=project(y,headBase+i*stride+2*depth).chunk(2,-1);
            estimates.push_back(parts[0]*at::sigmoid(parts[1]));
        };
        if(!fast){
            for(int i=0;i<60;i++){
                T y=x.select(1,i);
                for(int j=0;j<depth;j++)y=at::tanh(project(y,headBase+i*stride+j*2));
                finish(y,i);
            }
            return estimates;
        }
        auto ordered=x.transpose(0,1).contiguous();
        for(int first=0;first<60;first+=groupSize){
            auto& group=grouped[first/groupSize];
            T y=ordered.narrow(0,first,groupSize);
            for(int j=0;j<depth;j++)
                y=at::tanh(at::bmm(y,group.matrix[j])+group.bias[j]);
            for(int i=0;i<groupSize;i++)finish(y.select(0,i),first+i);
        }
        return estimates;
    }
public:
    InstV2(const char *path,bool gpu,bool optimize,bool harmony):device(gpu ? at::kMPS:at::kCPU),precision(gpu ? at::kHalf:at::kFloat),
        layers(harmony ? 12:24),depth(harmony ? 2:3),bandBase(2+11*layers),
        headBase(bandBase+180),stride(2*depth+2),fast(optimize){
        require(!gpu || at::hasMPS(),"PyTorch 无法访问 Metal 设备");
        if(gpu && fast)metal=std::make_unique<InstMetal>();
        Checkpoint file(path,harmony);
        auto load=[&](const auto& entries){
          require(std::size(entries)==size_t(headBase+60*stride),"模型层数不匹配");
          size_t cursor=0;
          for(auto entry:entries){
            // Packed weights follow index order. Keep the two rotary vectors in FP32.
            const bool half=file.compact && w.size()!=0 && w.size()!=12;
            const size_t offset=file.compact ? cursor:entry.offset;
            cursor=offset+entry.bytes/(half ? 2:1);
            require(cursor<=file.size,"权重越界");
            auto tensor=at::from_blob(const_cast<char*>(file.data+offset),{int64_t(entry.bytes/4)},half ? at::kHalf:at::kFloat);
            // Pack these weights on the host before upload. packHeads releases
            // every borrowed view before the checkpoint mapping is closed.
            if(fast && int(w.size())>=headBase && (int(w.size())-headBase)%stride<2*depth)w.push_back(tensor);
            else w.push_back(tensor.to(device,w.size()==0 || w.size()==12 ? at::kFloat:precision,false,true));
          }
          require(!file.compact || cursor==file.size,"精简模型权重数量不匹配");
        };
        if(harmony)load(Karaoke::storage);else load(storage);
        if(fast){
            packHeads();
            for(int i=0;i<60;i++)w[bandBase+i*3]=w[bandBase+i*3].to(at::kFloat);
            packAttention();
        }
        // Slaney mel filter supports include both edge bins.
        const double step=(15+27*std::log(22.05)/std::log(6.4))/61;
        for(int i=0;i<60;i++){
            const double m=i*step;
            start[i]=i==0 ? 0:1+int((m<15 ? m*200/3:1000*std::pow(6.4,(m-15)/27))*1024/22050);
            width[i]=int(w[bandBase+i*3].numel()/4);
            require(start[i]+width[i]<=Bins,"频带尺寸错误");
        }
    }
    Samples predict(Samples& stft,int frames){
        auto input=at::from_blob(stft.data(),{2050,frames,2},at::kFloat).transpose(0,1).contiguous().view({frames,4100}).to(device,precision);
        V bands;
        for(int i=0;i<60;i++){
            const int k=bandBase+i*3;
            bands.push_back(project(norm(input.narrow(1,start[i]*4,width[i]*4),k),k+1));
        }
        auto x=at::stack(bands,metal ? 0:1);
        bands.clear();
        for(int i=0;i<2;i++){
            if(fast && cs[i].defined() && cs[i].size(1)==(i ? 60:frames))continue;
            auto angle=at::arange(i ? 60:frames,w[0].options()).view({1,-1,1,1})*w[i ? 12:0];
            cs[i]=at::cos(angle).to(precision);
            sn[i]=at::sin(angle).to(precision);
        }
        for(int i=0;i<layers;i++)
            x=transformer(metal ? x:x.transpose(0,1).contiguous(),i,cs[i%2],sn[i%2]);
        // The fused last norm has already arranged the tensors by band.
        if(metal)x=x.transpose(0,1);
        // Fold the overlapping band estimates in FP32 on the host.
        Samples mask(stft.size(),0);
        int counts[Bins]={};
        auto estimates=estimate(x);
        auto flat=at::cat(estimates,1).to(at::kCPU,at::kFloat).contiguous();
        const float *values=flat.data_ptr<float>();
        int offset=0;
        for(int i=0;i<60;i++){
            for(int f=0;f<width[i];f++){
                int bin=start[i]+f;
                ++counts[bin];
                for(int t=0;t<frames;t++)for(int c=0;c<4;c++)
                    mask[((bin*2+c/2)*frames+t)*2+c%2]+=values[t*flat.size(1)+offset+4*f+c];
            }
            offset+=width[i]*4;
        }
        require(offset==flat.size(1),"掩码尺寸错误");
        for(int i=0;i<Bins;i++){
            require(counts[i]>0,"缺少频带");
            for(int j=0;j<4*frames;j++)mask[i*4*frames+j]/=counts[i];
        }
        return mask;
    }
};
