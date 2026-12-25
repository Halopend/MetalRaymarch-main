/* Mandelbulb: steps and misses of the usual and the proven distance rules, and a search
   for points where the usual derivative overestimates.
   cc -O3 mandelbulb.c -lm && ./a.out <power> <iterations> <bailout> <seed> */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#define MAXN 16
static int P,N; static double R;
typedef struct{double r[MAXN+1],h[MAXN+1],w[MAXN+1];int n;}Orb;   /* size, distance from axis, derivative */
static void step(double*x,const double*p){double r=sqrt(x[0]*x[0]+x[1]*x[1]+x[2]*x[2]),t=atan2(hypot(x[0],x[1]),x[2])*P,f=atan2(x[1],x[0])*P,q=pow(r,P);
 x[0]=q*sin(t)*cos(f)+p[0];x[1]=q*sin(t)*sin(f)+p[1];x[2]=q*cos(t)+p[2];}
static void orbit(const double*p,Orb*o){double x[3]={p[0],p[1],p[2]},w=1;o->n=0;for(int i=0;;i++){double r=sqrt(x[0]*x[0]+x[1]*x[1]+x[2]*x[2]);
  o->r[i]=r;o->h[i]=hypot(x[0],x[1]);o->w[i]=w;o->n=i;if(i==N||r>1e6)break;w=P*pow(r,P-1)*w+1;step(x,p);}}
static int inside(const double*p){double x[3]={p[0],p[1],p[2]};for(int i=0;;i++){if(x[0]*x[0]+x[1]*x[1]+x[2]*x[2]>R*R)return 0;if(i==N)return 1;step(x,p);}}
static int passes(double d,const Orb*o){double rho=d;if(o->r[0]-rho>R)return 1;for(int i=0;i<o->n;i++){double r=o->r[i],M=r+rho,h=o->h[i],a=h>0?fmin(P,r/h):P,b=h>rho?fmin(P,M/(h-rho)):P,sl=0;for(int j=0;j<P;j++)sl=sl*M+pow(r,j);
  rho=fmax(sl,P*sqrt(pow(r*M,P-1)*a*b))*rho+d;if(!(rho<1e30))return 0;if(o->r[i+1]-rho>R)return 1;}return 0;}
static double linear(const Orb*o){double e=0;for(int i=0;i<=o->n;i++)e=fmax(e,(o->r[i]-R)/o->w[i]);return e;}
static double logde(const Orb*o){int i=o->n;double r=o->r[i];return r>R?.5*log(r)*r/o->w[i]:0;}
static double best(const Orb*o){double lo=0,hi=8;for(int k=0;k<45;k++){double m=(lo+hi)/2;if(passes(m,o))lo=m;else hi=m;}return lo;}
static double u(void){return drand48();}
int main(int c,char**v){P=atoi(v[1]);N=atoi(v[2]);R=atof(v[3]);srand48(atoi(v[4]));enum{n=400,MO=4};
 const char*nm[MO]={"proven","log formula","linear estimate","1/4 log formula"};double st[MO]={0},past[MO]={0},sh[MO]={0};int tr=0;
 for(int k=0;k<n;k++){double o[3],d[3],a=2*M_PI*u(),z=2*u()-1,l=0;o[0]=3*sqrt(1-z*z)*cos(a);o[1]=3*sqrt(1-z*z)*sin(a);o[2]=3*z;
  for(int j=0;j<3;j++){d[j]=(2*u()-1)*.7-o[j];l+=d[j]*d[j];}l=sqrt(l);for(int j=0;j<3;j++)d[j]/=l;
  double tg=-1;for(double t=1.4;t<4.6;t+=.0001){double p[3];for(int j=0;j<3;j++)p[j]=o[j]+t*d[j];if(inside(p)){tg=t;break;}}if(tg<0)continue;tr++;
  for(int m=0;m<MO;m++){double t=0;int s=0;for(;s<20000&&t<8;){double p[3];for(int j=0;j<3;j++)p[j]=o[j]+t*d[j];Orb b;orbit(p,&b);s++;
    double q=m==0?best(&b):m==1?logde(&b):m==2?linear(&b):.25*logde(&b);if(q<1e-4*fmax(t,.1))break;t+=q;}st[m]+=s;past[m]+=t>tg+1e-9;sh[m]+=tg-t;}}
 printf("power %d, %d iterations, bailout %.1f: %d rays\n",P,N,R,tr);
 for(int m=0;m<MO;m++)printf("  %-16s steps %6.0f  went past %5.1f%%  mean distance short %.4f\n",nm[m],st[m]/tr,100*past[m]/tr,sh[m]/tr);
 /* search */
 double top[3]={0},bp[3][3],bq[3][3];int S=0;for(long it=0;it<2000000&&S<1500;it++){double q0[3];for(int j=0;j<3;j++)q0[j]=(2*u()-1)*1.2;if(it%3==0){q0[0]*=.02;q0[1]*=.02;}if(!inside(q0))continue;S++;
  for(int m=0;m<3;m++){double q[3],p[3],h=pow(10,-3*u()),cur=0;memcpy(q,q0,24);for(int j=0;j<3;j++)p[j]=q[j]+(2*u()-1)*h;
   for(int k=0;k<500;k++){double a[3],b[3],d=0;for(int j=0;j<3;j++){a[j]=p[j]+(2*u()-1)*h;b[j]=k%2?q[j]:q[j]+(2*u()-1)*h;}if(!inside(b)||inside(a)){h*=.99;continue;}
    for(int j=0;j<3;j++)d+=(a[j]-b[j])*(a[j]-b[j]);d=sqrt(d);if(d<1e-7)continue;Orb o;orbit(a,&o);double e=(m==0?best(&o):m==1?logde(&o):linear(&o))/d;
    if(e>cur){cur=e;memcpy(p,a,24);memcpy(q,b,24);h*=1.3;}else h*=.985;if(h<1e-8)break;}
   if(cur>top[m]){top[m]=cur;memcpy(bp[m],p,24);memcpy(bq[m],q,24);}}}
 for(int m=0;m<3;m++)printf("  worst %s / true distance: %.3f  at p=(%.14g %.14g %.14g) q=(%.14g %.14g %.14g)\n",nm[m],top[m],bp[m][0],bp[m][1],bp[m][2],bq[m][0],bq[m][1],bq[m][2]);}
