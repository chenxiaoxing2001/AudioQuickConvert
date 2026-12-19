// Offline Mel-Band RoFormer mask runner. Audio files are interleaved f32le stereo.
#include <Accelerate/Accelerate.h>
#ifndef USE_MPS
#include <onnxruntime_cxx_api.h>
#endif
#include <algorithm>
#include <cmath>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <vector>
#include <unistd.h>
#include <future>
#include <memory>
#include <thread>
using Samples=std::vector<float>;
using Shape=std::vector<int64_t>;
constexpr int N=2048, Bins=N/2+1, ModelHop=441, RapidHop=640;

static void require(bool ok,const char *text){if(!ok)throw std::runtime_error(text);}
#ifdef USE_MPS
#include "InstV2.hpp"
#else
static Ort::SessionOptions settings(int threads){
    Ort::SessionOptions opt;
    opt.SetIntraOpNumThreads(threads);
    opt.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_EXTENDED);
    opt.AddConfigEntry("session.intra_op.allow_spinning","0");
    return opt;
}
#endif
class Separator {
#ifdef USE_MPS
    InstV2 model;
#else
    Ort::Session session;
    Ort::MemoryInfo memory=Ort::MemoryInfo::CreateCpu(OrtArenaAllocator,OrtMemTypeDefault);
#endif
    FFTSetup fft=nullptr;
    float window[N],re[N],im[N];
    DSPSplitComplex z{re,im};
public:
#ifdef USE_MPS
    Separator(const char* path,bool gpu,bool fast,bool harmony):model(path,gpu,fast,harmony){
#else
    Separator(Ort::Env& env,const char* path,int threads):session(env,path,settings(threads)){
        Ort::AllocatorWithDefaultOptions alloc;
        require(session.GetInputCount()==1 && session.GetOutputCount()==1 &&
                std::string(session.GetInputNameAllocated(0,alloc).get())=="stft_repr" &&
                std::string(session.GetOutputNameAllocated(0,alloc).get())=="mask","模型接口不匹配");
        auto type=session.GetInputTypeInfo(0);
        auto input=type.GetTensorTypeAndShapeInfo();
        auto dims=input.GetShape();
        require(input.GetElementType()==ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT && dims.size()==4 &&
                dims[1]==2*Bins && dims[3]==2,"输入频谱尺寸不匹配");
#endif
        fft=vDSP_create_fftsetup(11,kFFTRadix2);
        require(fft,"无法初始化频谱变换");
        for(int i=0;i<N;i++)window[i]=0.5-0.5*std::cos(2*M_PI*i/N);
    }
    ~Separator(){if(fft)vDSP_destroy_fftsetup(fft);}
    Samples run(const Samples& mix,int count,int hop){
        // Dynamic time axis. Reflect-pad short tails, and use centred STFT
        // with a periodic Hann window and adjacent L/R bins.
        const int len=((std::max(count,44100)+hop-1)/hop)*hop;
        const int frames=1+len/hop;
        Samples stft(4*Bins*frames);
        auto index=[frames](int f,int c,int t){return 2*((2*f+c)*frames+t);};
        for(int t=0;t<frames;t++)for(int c=0;c<2;c++){
            for(int i=0;i<N;i++){
                int k=std::abs(t*hop+i-N/2);
                if(k>=len)k=2*(len-1)-k;
                if(k>=count){
                    if(count==1)k=0;
                    else{k%=2*(count-1);if(k>=count)k=2*(count-1)-k;}
                }
                re[i]=mix[2*k+c]*window[i];im[i]=0;
            }
            vDSP_fft_zip(fft,&z,1,11,FFT_FORWARD);
            for(int f=0;f<Bins;f++){
                int j=index(f,c,t);stft[j]=re[f];stft[j+1]=im[f];
            }
        }
#ifdef USE_MPS
        auto values=model.predict(stft,frames);
        const float *mask=values.data();
#else
        int64_t shape[]={1,2*Bins,frames,2};
        auto tensor=Ort::Value::CreateTensor<float>(memory,stft.data(),stft.size(),shape,4);
        const char *in="stft_repr",*out="mask";
        auto values=session.Run(Ort::RunOptions{nullptr},&in,&tensor,1,&out,1);
        auto type=values[0].GetTensorTypeAndShapeInfo();
        require(type.GetShape()==Shape{1,1,2*Bins,frames,2} &&
                type.GetElementType()==ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,"模型输出掩码不匹配");
        const float *mask=values[0].GetTensorData<float>();
#endif
        Samples inst(2*count),norm(count);
        for(int t=0;t<frames;t++)for(int c=0;c<2;c++){
            for(int f=0;f<Bins;f++){
                int j=index(f,c,t);
                re[f]=stft[j]*mask[j]-stft[j+1]*mask[j+1];
                im[f]=stft[j]*mask[j+1]+stft[j+1]*mask[j];
                if(f>0 && f<N/2){re[N-f]=re[f];im[N-f]=-im[f];}
            }
            im[0]=im[N/2]=0;
            vDSP_fft_zip(fft,&z,1,11,FFT_INVERSE);
            for(int i=0;i<N;i++){
                int k=t*hop+i-N/2;
                if(k<0 || k>=count)continue;
                inst[2*k+c]+=re[i]*window[i]/N;
                if(!c)norm[k]+=window[i]*window[i];
            }
        }
        for(int i=0;i<2*count;i++){
            inst[i]/=norm[i/2];
            require(std::isfinite(inst[i]),"模型输出异常，请检查输入音频和模型");
        }
        return inst;
    }
};

static void process(Separator& separator,Separator* second,bool gpu,bool rapid,bool harmony,const std::string& dir){
        // Keep the full CPU context. Smaller GPU tiles bound attention memory.
        // Opt-in speed preset only. Keep the output clock at 44.1 kHz and
        // use the same frame locations for analysis and Hann synthesis.
        const int hop=rapid ? RapidHop:ModelHop;
        const int Block=rapid ? 319*hop:(gpu ? 198450:(harmony ? 352800:485100));
        const int Overlap=rapid ? 16*hop:(gpu ? 44100:66150), Step=Block-Overlap;
        std::ifstream pcm(dir+"/mix.raw",std::ios::binary|std::ios::ate);
        int64_t bytes=pcm.tellg();
        require(bytes>0 && bytes%8==0,"音频数据不完整");
        int64_t total=bytes/8;
        // Inst v2 estimates the accompaniment. Karaoke estimates lead vocals,
        // leaving backing vocals in the residual of the isolated vocal mix.
        std::ofstream predicted(dir+(harmony ? "/主唱.raw":"/伴奏.raw"),std::ios::binary);
        std::ofstream residual(dir+(harmony ? "/和声.raw":"/人声.raw"),std::ios::binary);
        require(predicted.good() && residual.good(),"无法创建分离文件");
        std::cout<<"0 "<<total<<std::endl;
        Samples previous;
        auto load=[&](int64_t start){
            const int size=std::min<int64_t>(Block,total-start);
            Samples mix(size*2);
            pcm.seekg(start*8);
            pcm.read(reinterpret_cast<char*>(mix.data()),size*8);
            require(pcm.good(),"无法读取音频片段");
            return mix;
        };
        // Compute adjacent blocks independently, but always blend and write in order.
        auto writeBlock=[&](int64_t start,Samples& mix,Samples inst){
            const int size=int(mix.size()/2);
            bool last=start+size==total;
            int writeCount=last?size:Step;
            if(!previous.empty()){
                for(int i=0;i<Overlap;i++){
                    float w=0.5-0.5*std::cos(M_PI*i/(Overlap-1));
                    for(int j=2*i;j<=2*i+1;j++)inst[j]=w*inst[j]+(1-w)*previous[2*Step+j];
                }
            }
            for(int i=0;i<writeCount*2;i++)mix[i]-=inst[i];
            predicted.write(reinterpret_cast<char*>(inst.data()),writeCount*8);
            residual.write(reinterpret_cast<char*>(mix.data()),writeCount*8);
            // The progress message commits a readable prefix to both encoders.
            predicted.flush();residual.flush();
            require(predicted.good() && residual.good(),"分离文件写入失败，请检查磁盘空间");
            std::cout<<(start+writeCount)<<" "<<total<<std::endl;
            previous=std::move(inst);
            return last;
        };
        for(int64_t start=0;start<total;start+=Step){
            auto mix=load(start);
            Samples next;
            std::future<Samples> pending;
            if(second && total-start>Block){
                next=load(start+Step);
                pending=std::async(std::launch::async,[&]{return second->run(next,int(next.size()/2),hop);});
            }
            if(gpu)alarm(60);
            auto inst=separator.run(mix,int(mix.size()/2),hop);
            if(gpu){alarm(0);std::cout<<"mps-ok"<<std::endl;}
            if(writeBlock(start,mix,std::move(inst)))break;
            if(pending.valid()){
                start+=Step;
                if(writeBlock(start,next,pending.get()))break;
            }
        }
        predicted.close();residual.close();
        require(predicted.good() && residual.good(),"无法保存分离文件");
}

int main(int argc,char**argv){
    try{
        if(argc==2 && std::string(argv[1])=="--check"){
#ifdef USE_MPS
            std::cout<<"LibTorch MPS "<<(at::hasMPS()?"available":"unavailable")<<std::endl;
            return 0;
#else
            for(auto &p:Ort::GetAvailableProviders())std::cout<<p<<" ";
            std::cout<<OrtGetApiBase()->GetVersionString()<<std::endl;return 0;
#endif
        }
        bool harmony=false;
#ifdef USE_MPS
        harmony=argc==5 && std::string(argv[4])=="karaoke";
        if(harmony)--argc;
#endif
        require(argc==3 || argc==4,"分离参数不完整");
        const bool gpu=std::string(argv[2])=="gpu";
        const bool rapid=gpu && argc==4 && std::string(argv[3])=="rapid";
        std::unique_ptr<Separator> second;
#ifdef USE_MPS
        require(gpu || std::string(argv[2])=="reference","无效的计算模式");
        if(gpu)alarm(30);
        c10::InferenceMode inference;
        if(!gpu)at::set_num_threads(8);
        const bool fast=rapid || (argc==4 && std::string(argv[3])=="fast");
        Separator separator(argv[1],gpu,fast,harmony);
#else
        require(!gpu,"请使用 MPS 分离引擎");
        Ort::Env env(ORT_LOGGING_LEVEL_ERROR,"AudioSeparation");
        env.DisableTelemetryEvents();
        const bool parallel=std::string(argv[2])=="cpu2";
        int cores=argc==4 ? std::atoi(argv[3]):int(std::thread::hardware_concurrency());
        cores=std::clamp(cores>0 ? cores:8,1,16);
        const int threads=parallel ? std::max(1,cores/2):cores;
        Separator separator(env,argv[1],threads);
        if(parallel){
            try{second=std::make_unique<Separator>(env,argv[1],threads);}
            catch(const std::exception&){ /* Keep the first session if memory is tight. */ }
        }
#endif
        if(gpu)alarm(0);
        // Reuse sessions across the batch. NUL is the only byte forbidden in file paths.
        std::string directory;
        while(std::getline(std::cin,directory,'\0') && !directory.empty()){
            process(separator,second.get(),gpu,rapid,harmony,directory);
            std::cout<<"done"<<std::endl;
        }
        return 0;
    }catch(const std::exception& e){
        std::string error=e.what();
        std::cout<<"error "<<error.substr(0,std::min<size_t>(error.find('\n'),320))<<std::endl;
        return 1;
    }
}
