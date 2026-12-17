#include "PostJPEG.h"
#include <stdio.h>
#include "jpeg/jpeglib.h"
#include <setjmp.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <stdatomic.h>
#include <mach/mach.h>
struct post_cancel { atomic_int cancelled; };
post_cancel *post_cancel_create(void) { return calloc(1, sizeof(post_cancel)); }
void post_cancel_set(post_cancel *t) { if(t) atomic_store(&t->cancelled, 1); }
int post_cancelled(post_cancel *t) { return t && atomic_load(&t->cancelled); }
void post_cancel_free(post_cancel *t) { free(t); }
void post_free(void *p) { free(p); }
uint64_t post_peak_memory(void) {
    task_vm_info_data_t info; mach_msg_type_number_t count=TASK_VM_INFO_COUNT;
    if(task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count)!=KERN_SUCCESS) return 0;
    return info.ledger_phys_footprint_peak > info.phys_footprint ? info.ledger_phys_footprint_peak : info.phys_footprint;
}
uint64_t post_current_memory(void) {
    task_vm_info_data_t info; mach_msg_type_number_t count=TASK_VM_INFO_COUNT;
    if(task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count)!=KERN_SUCCESS) return 0;
    return info.phys_footprint;
}
static float enc(float x) { x=fmaxf(0,x); return x<=0.0031308f ? 12.92f*x : 1.055f*powf(x,1.f/2.4f)-0.055f; }
static double lanczos(double x) {
    x=fabs(x); if(x<1e-10) return 1; if(x>=3) return 0;
    double p=M_PI*x; return sin(p)*sin(p/3)/(p*p/3);
}
typedef struct { int first, count; float *v; } weights;
static weights *table(int n, int bound, double origin, double extent) {
    weights *a=calloc(n,sizeof(weights)); if(!a)return NULL;
    double scale=fmax(1,extent/n);
    for(int x=0;x<n;x++) {
        double c=origin+(x+0.5)*extent/n-0.5;
        int lo=(int)ceil(c-3*scale), hi=(int)floor(c+3*scale);
        a[x].first=lo; a[x].count=hi-lo+1; a[x].v=malloc(a[x].count*sizeof(float));
        if(!a[x].v) { for(int k=0;k<x;k++)free(a[k].v); free(a); return NULL; }
        double sum=0; for(int i=0;i<a[x].count;i++){ double v=lanczos((lo+i-c)/scale); a[x].v[i]=(float)v; sum+=v; }
        for(int i=0;i<a[x].count;i++)a[x].v[i]/=(float)sum;
    } return a;
}
static void table_free(weights *a,int n){if(a){for(int i=0;i<n;i++)free(a[i].v);free(a);}}
int post_resize(const float *src,int sw,int sh,float *dst,int dw,int dh,double cx,double cy,double cw,double ch,int ox,int oy,int rw,int rh,const float *bg,int encoded,post_cancel *t) {
    weights *xt=table(rw,sw,cx,cw), *yt=table(rh,sh,cy,ch);
    float *tmp=malloc((size_t)sh*rw*4*sizeof(float));
    if(!xt||!yt||!tmp){table_free(xt,rw);table_free(yt,rh);free(tmp);return -1;}
    int status=0;
    for(int y=0;y<sh;y++) {
        if(post_cancelled(t)){status=1;goto done;}
        for(int x=0;x<rw;x++) {
            float v[4]={0}; weights a=xt[x];
            for(int i=0;i<a.count;i++) {
                int xx=a.first+i; xx=xx<0?0:(xx>=sw?sw-1:xx);
                const float *s=src+((size_t)y*sw+xx)*4;
                if(encoded){ float alpha=s[3]; for(int c=0;c<3;c++)v[c]+=enc(alpha>1e-8?s[c]/alpha:0)*alpha*a.v[i]; }
                else for(int c=0;c<3;c++)v[c]+=s[c]*a.v[i];
                v[3]+=s[3]*a.v[i];
            }
            memcpy(tmp+((size_t)y*rw+x)*4,v,sizeof(v));
        }
    }
    for(size_t p=0;p<(size_t)dw*dh;p++)for(int c=0;c<3;c++)dst[p*3+c]=encoded?enc(bg[c]):bg[c];
    for(int y=0;y<rh;y++) {
        if(post_cancelled(t)){status=1;goto done;}
        for(int x=0;x<rw;x++) {
            float v[4]={0}; weights a=yt[y];
            for(int i=0;i<a.count;i++){int yy=a.first+i;yy=yy<0?0:(yy>=sh?sh-1:yy); const float *s=tmp+((size_t)yy*rw+x)*4;for(int c=0;c<4;c++)v[c]+=s[c]*a.v[i];}
            float alpha=fminf(1,fmaxf(0,v[3]));
            // Keep premultiplied colour consistent when alpha ringing is clipped.
            float factor=v[3]>1e-8?alpha/v[3]:0;
            for(int c=0;c<3;c++) dst[((size_t)(y+oy)*dw+x+ox)*3+c]=v[c]*factor+(1-alpha)*(encoded?enc(bg[c]):bg[c]);
        }
    }
 done: table_free(xt,rw);table_free(yt,rh);free(tmp);return status;
}
int post_sharpen(float *rgb,int w,int h,double radius,double amount,double threshold,post_cancel *t) {
    if(amount==0)return 0;
    size_t n=(size_t)w*h; float *l=malloc(n*sizeof(float)), *b=malloc(n*sizeof(float));
    if(!l||!b){free(l);free(b);return -1;}
    int r=(int)ceil(radius*3); float k[17],sum=0;
    for(int i=-r;i<=r;i++){k[i+r]=exp(-(i*i)/(2*radius*radius));sum+=k[i+r];}
    for(int i=0;i<2*r+1;i++)k[i]/=sum;
    for(size_t i=0;i<n;i++)l[i]=0.2126f*rgb[i*3]+0.7152f*rgb[i*3+1]+0.0722f*rgb[i*3+2];
    for(int y=0;y<h;y++)for(int x=0;x<w;x++){float v=0;for(int i=-r;i<=r;i++){int xx=x+i;xx=xx<0?0:(xx>=w?w-1:xx);v+=l[(size_t)y*w+xx]*k[i+r];}b[(size_t)y*w+x]=v;}
    for(int y=0;y<h;y++){
        if(post_cancelled(t)){free(l);free(b);return 1;}
        for(int x=0;x<w;x++){float v=0;for(int i=-r;i<=r;i++){int yy=y+i;yy=yy<0?0:(yy>=h?h-1:yy);v+=b[(size_t)yy*w+x]*k[i+r];}size_t p=(size_t)y*w+x;float d=l[p]-v;d=fabsf(d)<threshold?0:fminf(0.03f,fmaxf(-0.03f,d*amount));for(int c=0;c<3;c++)rgb[p*3+c]+=d;}
    }free(l);free(b);return 0;
}
static float noise(uint64_t *s) { *s=*s*6364136223846793005ULL+1442695040888963407ULL; return (float)((*s>>40)&0xFFFFFF)/16777216.f; }
void post_quantize(const float *rgb,uint8_t *out,size_t pixels,int encoded,int dither,uint64_t seed){
    for(size_t i=0;i<pixels*3;i++){float v=encoded?rgb[i]:enc(rgb[i]);float d=dither?(noise(&seed)-noise(&seed))*0.5f:0;out[i]=(uint8_t)fminf(255,fmaxf(0,floorf(v*255+d+0.5f)));}
}
struct post_error { struct jpeg_error_mgr base; jmp_buf jump; char *message; size_t size; };
static void fail(j_common_ptr c){struct post_error *e=(struct post_error*)c->err;char msg[JMSG_LENGTH_MAX];(*c->err->format_message)(c,msg);snprintf(e->message,e->size,"%s",msg);longjmp(e->jump,1);}
int post_jpeg(const uint8_t *rgb,int w,int h,int q,const uint8_t *icc,size_t icc_size,uint8_t **out,unsigned long *out_size,char *error,size_t error_size){
    struct jpeg_compress_struct c={0}; struct post_error e;
    c.err=jpeg_std_error(&e.base);e.base.error_exit=fail;e.message=error;e.size=error_size;
    if(setjmp(e.jump)){jpeg_destroy_compress(&c);free(*out);*out=NULL;return -1;}
    jpeg_create_compress(&c);jpeg_mem_dest(&c,out,out_size);
    c.image_width=w;c.image_height=h;c.input_components=3;c.in_color_space=JCS_RGB;
    jpeg_set_defaults(&c);jpeg_set_quality(&c,q,TRUE);
    for(int i=0;i<3;i++){c.comp_info[i].h_samp_factor=1;c.comp_info[i].v_samp_factor=1;}
    c.optimize_coding=TRUE;c.dct_method=JDCT_ISLOW;c.write_JFIF_header=TRUE;
    jpeg_start_compress(&c,TRUE);jpeg_write_icc_profile(&c,icc,(unsigned int)icc_size);
    while(c.next_scanline<c.image_height){JSAMPROW row=(JSAMPROW)(rgb+(size_t)c.next_scanline*w*3);jpeg_write_scanlines(&c,&row,1);}
    jpeg_finish_compress(&c);jpeg_destroy_compress(&c);return 0;
}
#include <zlib.h>
int post_inflate(const uint8_t *s,size_t n,uint8_t *d,unsigned long *dn){return uncompress(d,dn,s,n);}

int post_deflate(const uint8_t *s,size_t n,uint8_t *d,unsigned long *dn){return compress2(d,dn,s,n,6);}

#include <malloc/malloc.h>
void post_release_cached_memory(void) { malloc_zone_pressure_relief(NULL, 0); }
