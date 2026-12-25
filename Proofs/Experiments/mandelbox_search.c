/* Searches for points where the usual estimate exceeds the true distance.
   cc -O3 mandelbox_search.c -lm && ./a.out <dimension> <scale> <inner radius squared> <bailout> <seed> */
#include <stdio.h>
#include <stdlib.h>
#include <math.h>
#include <string.h>
#define N 12
typedef struct {double r[N], x[N+1], w[N+1];} Orb;
static double S,M,R; static int DIM;
static double sf(double r){return fmax(1,1/fmax(r*r,M));}
static void orbit(const double*p,Orb*o){double x[5],n=0;for(int j=0;j<DIM;j++){x[j]=p[j];n+=x[j]*x[j];}
  o->x[0]=sqrt(n);o->w[0]=1;
  for(int i=0;i<N;i++){double b[5],q=0;for(int j=0;j<DIM;j++){b[j]=2*fmax(-1,fmin(x[j],1))-x[j];q+=b[j]*b[j];}
    double r=sqrt(q),c=sf(r);n=0;for(int j=0;j<DIM;j++){x[j]=S*c*b[j]+p[j];n+=x[j]*x[j];}
    o->r[i]=r;o->x[i+1]=sqrt(n);o->w[i+1]=fabs(S)*c*o->w[i]+1;}}
/* the check of theorem mandelbox_step; returns the first level that proves it, or -1 */
static int passes(double d,const Orb*o){double C=fmax(1,1/M),rho=d;if(o->x[0]-rho>R)return 0;
  for(int i=0;i<N;i++){double r=o->r[i],g=sqrt(sf(r)*sf(fmax(r-rho,0)));rho=fabs(S)*g*rho+d;if(o->x[i+1]-rho>R)return i+1;}return -1;}
static double est(const Orb*o){double e=0;for(int i=0;i<=N;i++)e=fmax(e,(o->x[i]-R)/o->w[i]);return e;}
static double best(const Orb*o,double hi){double lo=0;hi*=4;for(int k=0;k<40;k++){double m=(lo+hi)/2;if(passes(m,o)>=0)lo=m;else hi=m;}return lo;}
static int cmp(const void*a,const void*b){double x=*(double*)a-*(double*)b;return(x>0)-(x<0);}
static double u(){return drand48();}

static int inside(const double*p){double x[5];for(int j=0;j<DIM;j++)x[j]=p[j];
 for(int i=0;i<=N;i++){double n=0;for(int j=0;j<DIM;j++)n+=x[j]*x[j];if(n>R*R)return 0;if(i==N)break;double q=0,b[5];
  for(int j=0;j<DIM;j++){b[j]=2*fmax(-1,fmin(x[j],1))-x[j];q+=b[j]*b[j];}double c=sf(sqrt(q));for(int j=0;j<DIM;j++)x[j]=S*c*b[j]+p[j];}return 1;}

/* maximise estimate(p) / |p - q| over p outside and q inside; above 1 disproves the bound */
int main(int ac,char**av){DIM=atoi(av[1]);S=atof(av[2]);M=atof(av[3]);R=atof(av[4]);srand48(atoi(av[5]));
 double bestr=0,bp[5],bq[5],bproof=0;long starts=0,over=0;double T=R/(fabs(S)>1?1.5:1);
 for(long it=0;it<4000000&&starts<4000;it++){double q[5],p[5];for(int j=0;j<DIM;j++)q[j]=(2*u()-1)*T*.6;if(!inside(q))continue;starts++;
  double sc=pow(10,-3*u());for(int j=0;j<DIM;j++)p[j]=q[j]+(2*u()-1)*sc;double cur=0,h=sc;
  for(int k=0;k<1500;k++){double a[5],b[5];for(int j=0;j<DIM;j++){a[j]=p[j]+(2*u()-1)*h;b[j]=(k%2)?q[j]:q[j]+(2*u()-1)*h;}
   if(!inside(b)){h*=.995;continue;}double d=0;for(int j=0;j<DIM;j++)d+=(a[j]-b[j])*(a[j]-b[j]);d=sqrt(d);if(d<1e-9)continue;
   Orb o;orbit(a,&o);double r=est(&o)/d;if(r>cur){cur=r;memcpy(p,a,40);memcpy(q,b,40);h*=1.3;}else h*=.99;if(h<1e-10)break;}
  if(cur>1.0001)over++;if(cur>bestr){bestr=cur;memcpy(bp,p,40);memcpy(bq,q,40);Orb o;orbit(p,&o);double d=0;for(int j=0;j<DIM;j++)d+=(p[j]-q[j])*(p[j]-q[j]);bproof=best(&o,est(&o))/sqrt(d);}}
 printf("%dD s=%4.1f m=%.2f R=%.0f: worst estimate/true distance %.3f (above 1 in %ld of %ld searches); proven bound there %.3f",DIM,S,M,R,bestr,over,starts,bproof);
 if(bestr>1){printf("  p=");for(int j=0;j<DIM;j++)printf("%.5f ",bp[j]);printf("q=");for(int j=0;j<DIM;j++)printf("%.5f ",bq[j]);}puts("");}
