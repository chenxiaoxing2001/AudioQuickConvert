// Inst v2 and Karaoke. All dispatches share the LibTorch MPS command stream.
// Bind tensors directly, including their byte offsets. No host copies or waits.
#pragma once
#include <ATen/native/mps/MetalShaderLibrary.h>

class InstMetal {
    using T=at::Tensor;
    using Kernel=std::shared_ptr<at::native::mps::MetalKernelFunction>;
    at::native::mps::MetalShaderLibrary library{R"METAL(
#include <metal_stdlib>
using namespace metal;

// Gather a variable-width frequency slice and normalize in one pass.
kernel void bandNorm(device const half4* x,device const float4* gamma,
                     device half4* y,constant uint2& dims,
                     uint tid [[thread_position_in_grid]],uint lane [[thread_index_in_simdgroup]]) {
    uint row=tid/32;
    float ss=0;
    for(uint i=lane;i<dims.x;i+=32){
        float4 a=float4(x[row*1025+i]);
        ss+=dot(a,a);
    }
    float scale=sqrt(float(dims.x*4))/max(sqrt(simd_sum(ss)),1e-12f);
    for(uint i=lane;i<dims.x;i+=32)
        y[row*dims.x+i]=half4(float4(x[row*1025+i])*scale*gamma[i]);
}

// Each SIMD group normalizes a 384-channel vector. For the final norm,
// write directly in the layout expected by the next transformer.
kernel void norm384(device const half4* x,device const float4* gamma,
                    device half4* out,constant uint2& dims,
                    uint tid [[thread_position_in_grid]],uint lane [[thread_index_in_simdgroup]]) {
    uint row=tid/32;
    uint dst=dims.x ? (row%dims.x)*dims.y+row/dims.x : row;
    uint a=row*96+lane, b=dst*96+lane;
    float4 v0=float4(x[a]),v1=float4(x[a+32]),v2=float4(x[a+64]);
    float ss=simd_sum(dot(v0,v0)+dot(v1,v1)+dot(v2,v2));
    float scale=sqrt(384.0f)/max(sqrt(ss),1e-12f);
    out[b]=half4(v0*scale*gamma[lane]);
    out[b+32]=half4(v1*scale*gamma[lane+32]);
    out[b+64]=half4(v2*scale*gamma[lane+64]);
}

// Projected rows are Q[512], K[512], V[512], gate[8]. Apply rotary
// embedding and permute all heads while reading each projection once.
kernel void ropeQKV(device const half2* src,device const half* cs,device const half* sn,
                    device half2* q,device half2* k,device half2* v,
                    constant uint2& dims,uint tid [[thread_position_in_grid]]) {
    uint row=tid/256, col=tid%256, pos=row%dims.x;
    uint angle=pos*32+col%32;
    uint dst=((row/dims.x*8+col/32)*dims.x+pos)*32+col%32;
    uint base=row*(dims.y/2)+col;
    half c=cs[angle],s=sn[angle];
    half2 a=src[base],b=src[base+256];
    q[dst]=half2(a.x*c-a.y*s,a.y*c+a.x*s);
    k[dst]=half2(b.x*c-b.y*s,b.y*c+b.x*s);
    v[dst]=src[base+512];
}

// Reverse the head permutation and perform the learned per-head gating.
kernel void gateHeads(device const half4* src,device const half* gates,
                      device const half* bias,device half4* dst,
                      constant uint2& dims,uint tid [[thread_position_in_grid]]) {
    uint row=tid/128, head=(tid/16)%8;
    uint base=((row/dims.x*8+head)*dims.x+row%dims.x)*16+tid%16;
    half g=gates[row*dims.y+head]+bias[head];
    dst[tid]=src[base]*half(1.0f/(1.0f+exp(-float(g))));
}
)METAL"};
    Kernel band=library.getKernelFunction("bandNorm");
    Kernel norm=library.getKernelFunction("norm384");
    Kernel rope=library.getKernelFunction("ropeQKV");
    Kernel gate=library.getKernelFunction("gateHeads");
    void run(const Kernel& kernel,uint64_t threads,std::initializer_list<T> tensors,uint32_t a,uint32_t b){
        const uint32_t dims[]={a,b};
        kernel->runCommandBlock([&]{
            kernel->startEncoding();
            unsigned i=0;
            for(auto& t:tensors)kernel->setArg(i++,static_cast<const at::TensorBase&>(t));
            kernel->setArg(i,dims,sizeof(dims));
            kernel->dispatch(threads,256);
        });
    }
public:
    InstMetal(){require(norm->getThreadExecutionWidth()==32,"需要 32 通道 Metal SIMD 支持");}
    T bandNorm(const T& x,const T& weight){
        require(x.stride(0)==4100 && x.size(1)==weight.numel() && x.size(1)%4==0,"频带归一化尺寸错误");
        auto y=at::empty(x.sizes(),x.options());
        run(band,x.size(0)*32,{x,weight,y},x.size(1)/4,0);
        return y;
    }
    T normalize(const T& x,const T& weight,bool transpose=false){
        require(x.is_contiguous() && x.size(2)==384 && weight.numel()==384,"归一化尺寸错误");
        auto y=at::empty({x.size(transpose?1:0),x.size(transpose?0:1),384},x.options());
        run(norm,x.numel()/12,{x,weight,y},transpose?x.size(1):0,x.size(0));
        return y;
    }
    T attention(const T& p,const T& cs,const T& sn,const T& bias){
        auto batch=p.size(0),length=p.size(1);
        require(p.is_contiguous() && p.size(2)==1544,"注意力投影尺寸错误");
        auto q=at::empty({batch,8,length,64},p.options());
        auto k=at::empty_like(q),v=at::empty_like(q);
        run(rope,batch*length*256,{p,cs,sn,q,k,v},length,p.size(2));
        auto attn=at::scaled_dot_product_attention(q,k,v).contiguous();
        auto y=at::empty({batch,length,512},p.options());
        run(gate,y.numel()/4,{attn,p.narrow(2,1536,8),bias,y},length,p.size(2));
        return y;
    }
};
