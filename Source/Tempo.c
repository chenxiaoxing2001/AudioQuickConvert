// Audio-only tempo estimate. Accumulate power across channels, not a mono sum.
#include "bridge.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

enum { BANDS=6, FPS=200, MAX_HOPS=FPS*600, MAX_LAG=1200 };
struct TempoState {
    int rate,channels,ch,phase,n,frames;
    double alpha[BANDS-1],lp[32][BANDS-1],energy[BANDS],history[8][BANDS];
    double window[BANDS],low[BANDS],high[BANDS];
    float onset[MAX_HOPS];
};
TempoState *tempo_create(int rate,int channels){
    if(rate<1000 || channels<1 || channels>32)return NULL;
    TempoState *s=calloc(1,sizeof(TempoState));
    if(!s)return NULL;
    s->rate=rate;s->channels=channels;
    const double hz[]={95,220,550,1500,3800};
    for(int i=0;i<BANDS-1;i++)s->alpha[i]=1-exp(-2*M_PI*hz[i]/rate);
    return s;
}
void tempo_free(TempoState *s){free(s);}
static void hop(TempoState *s){
    int n=s->n;
    double flux=0;
    for(int b=0;b<BANDS;b++){
        // Very low sustained notes can produce regular 5 ms energy ripples
        // without any beats. Compare 200 ms envelopes after filter warmup.
        const int span=FPS/5;
        s->window[b]+=s->energy[b];
        if((n+1)%span==0){
            double power=s->window[b];
            if(n+1==2*span)s->low[b]=s->high[b]=power;
            if(n+1>2*span){
                s->low[b]=fmin(s->low[b],power);
                s->high[b]=fmax(s->high[b],power);
            }
            s->window[b]=0;
        }
        double v=sqrt(s->energy[b]/s->frames);
        s->energy[b]=0;
        double e=log1p(120*v);
        s->history[n%8][b]=e;
        if(n>=8){
            double now=(e+s->history[(n-1)%8][b]+s->history[(n-2)%8][b])/3;
            double past=0;
            for(int k=4;k<=7;k++)past+=s->history[(n-k)%8][b]*0.25;
            double rise=now-past;
            if(rise>0)flux+=rise*(b<2?1.3:1);
        }
    }
    s->onset[n]=(float)flux;s->frames=0;s->n++;
}
void tempo_feed(TempoState *s,const double *samples,size_t count){
    if(!s || s->n==MAX_HOPS)return;
    for(size_t i=0;i<count;i++){
        double x=isfinite(samples[i])?samples[i]:0;
        double *mem=s->lp[s->ch],prev=0;
        for(int b=0;b<BANDS-1;b++){
            mem[b]+=s->alpha[b]*(x-mem[b]);
            double y=mem[b]-prev;
            s->energy[b]+=y*y;
            prev=mem[b];
        }
        s->energy[BANDS-1]+=(x-prev)*(x-prev);
        if(++s->ch==s->channels){
            s->ch=0;s->frames++;
            s->phase+=FPS;
            if(s->phase>=s->rate){
                s->phase-=s->rate;hop(s);
                if(s->n==MAX_HOPS)return;
            }
        }
    }
}
static double interp(const double *c,double lag){
    int j=(int)lag;
    double t=lag-j;
    return c[j]+t*(c[j+1]-c[j]+0.5*(1-t)*(2*c[j]-c[j-1]-c[j+1]));
}
double tempo_result(TempoState *s){
    if(!s || s->n<6*FPS)return 0;
    double lo=0,hi=0;
    for(int b=0;b<BANDS;b++){lo+=s->low[b];hi+=s->high[b];}
    if(hi<=1.10*lo)return 0;
    int n=s->n;
    double power=0;
    for(int i=0;i<n;i++)power+=s->onset[i]*s->onset[i];
    double rms=sqrt(power/n);
    if(rms<0.012)return 0;
    float *z=calloc(n,sizeof(float));
    if(!z)return 0;
    // Remove the slowly varying baseline and cap isolated transients.
    double avg=0,mean=0;
    int attacks=0,last=-100;
    for(int i=0;i<n;i++){
        if(i+20<n)avg+=s->onset[i+20];
        if(i>=21)avg-=s->onset[i-21];
        if(!i)for(int k=0;k<20;k++)avg+=s->onset[k];
        double a=fmax(0,s->onset[i]-avg/41-0.08*rms);
        if(a>rms && i-last>30){attacks++;last=i;}
        z[i]=fmin(a/rms,4.0);
        mean+=z[i];
    }
    if(attacks<5){free(z);return 0;}
    mean/=n;
    double norm=0;
    for(int i=0;i<n;i++){z[i]-=mean;norm+=z[i]*z[i];}
    if(norm<0.0001){free(z);return 0;}
    double ac[MAX_LAG+1]={0},c[MAX_LAG+1]={0};
    for(int k=25;k<=MAX_LAG && k<n;k++){
        double dot=0;
        for(int i=k;i<n;i++)dot+=(double)z[i]*z[i-k];
        ac[k]=dot/norm;
    }
    free(z);
    for(int k=28;k<MAX_LAG-2;k++)
        c[k]=(ac[k-2]+4*ac[k-1]+6*ac[k]+4*ac[k+1]+ac[k+2])/16;
    double best=0,bpm=0;
    // Match multiple beat intervals to suppress isolated coincidences.
    for(int step=1000;step<=4200;step++){
        double rate=step*0.05,lag=60.0*FPS/rate;
        double one=interp(c,lag),two=interp(c,2*lag);
        double score=one+0.72*two+0.45*interp(c,3*lag)+0.5*interp(c,4*lag);
        if(one<0.055 || score<0.20)continue;
        double octave=log2(rate/116.0);
        score*=exp(-0.18*octave*octave);
        if(interp(c,lag/2)>0.83*one)score*=0.78;
        if(score>best){best=score;bpm=rate;}
    }
    if(!bpm)return 0;
    // Refine the period from longer repeats without jumping to another octave.
    double num=0,den=0;
    const double period=60.0*FPS/bpm;
    for(int k=1;k<=16 && k*period+6<MAX_LAG && k*period<n*0.48;k++){
        int center=(int)round(k*period),j=center;
        for(int t=center-3;t<=center+3;t++)if(c[t]>c[j])j=t;
        if(abs(j-center)==3 || c[j]<0.07)continue;
        double curvature=2*c[j]-c[j-1]-c[j+1];
        if(curvature<=0)continue;
        double peak=j+0.5*(c[j+1]-c[j-1])/curvature;
        num+=k*peak*c[j];den+=k*k*c[j];
    }
    if(den>0){
        double tuned=60.0*FPS*den/num;
        if(fabs(tuned-bpm)<1 && tuned>=50 && tuned<=210)bpm=tuned;
    }
    return round(bpm*100)/100;
}
