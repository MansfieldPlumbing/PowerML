// Encoder projection kernels from the PowerML native prototype.
// TRACE_PROJECTION adds a pre-GELU output for diagnostics.
RWByteAddressBuffer Input : register(u0);
RWByteAddressBuffer Output : register(u1);
RWByteAddressBuffer Waveform : register(u2);
RWByteAddressBuffer Mean : register(u3);
RWByteAddressBuffer Dev : register(u4);
float Erf(float x)
{
    float t=1.0/(1.0+0.3275911*abs(x));
    float p=(((((1.061405429*t-1.453152027)*t)+1.421413741)*t-0.284496736)*t+0.254829592)*t;
    return sign(x)*(1-p*exp(-x*x));
}
float Gelu(float x){return 0.5*x*(1+Erf(x*0.7071067811865475));}
[RootSignature("UAV(u0), UAV(u1), UAV(u2), UAV(u3), UAV(u4)")]
[numthreads(256,1,1)]
void EncoderSpectral(uint3 id:SV_DispatchThreadID)
{
    uint i=id.x, count=48*512*336;
    if(i>=count)return;
    uint frame=i%336, freq=(i/336)%512, outc=i/(336*512);
    float v=asfloat(Mean.Load(4*outc));
    for(uint c=0;c<4;c++) for(uint k=0;k<8;k++){
        int f=int(4*freq+k)-2;
        if(f>=0 && f<2048){
            float x=asfloat(Input.Load(4*((c*2048+uint(f))*336+frame)));
            float w=asfloat(Waveform.Load(4*((outc*4+c)*8+k)));
            v+=x*w;
        }
    }
#ifdef TRACE_PROJECTION
    Dev.Store(4*i,asuint(v));
#endif
    Output.Store(4*i,asuint(Gelu(v)));
}
[RootSignature("UAV(u0), UAV(u1), UAV(u2), UAV(u3), UAV(u4)")]
[numthreads(256,1,1)]
void EncoderWave(uint3 id:SV_DispatchThreadID)
{
    uint i=id.x, count=48*85995;
    if(i>=count)return;
    uint pos=i%85995, outc=i/85995;
    float v=asfloat(Mean.Load(4*outc));
    for(uint c=0;c<2;c++) for(uint k=0;k<8;k++){
        int t=int(4*pos+k)-2;
        if(t>=0 && t<343980){
            float x=asfloat(Input.Load(4*(c*343980+uint(t))));
            float w=asfloat(Waveform.Load(4*((outc*2+c)*8+k)));
            v+=x*w;
        }
    }
#ifdef TRACE_PROJECTION
    Dev.Store(4*i,asuint(v));
#endif
    Output.Store(4*i,asuint(Gelu(v)));
}
