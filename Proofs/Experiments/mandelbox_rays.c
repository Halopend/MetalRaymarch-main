/* Steps and misses of each distance rule against densely sampled rays.
   cc -O3 mandelbox_rays.c -lm && ./a.out <dimension> <scale> <inner radius squared> <bailout> */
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
int main(int ac,char**av){DIM=atoi(av[1]);S=atof(av[2]);M=atof(av[3]);R=atof(av[4]);double sp=S==3?2.5:5;srand48(7);
 enum{n=240,MO=5};const char*nm[MO]={"proven, best step","usual estimate","size/derivative","proven, 4 tries","proven, 8 tries"};
 static long fb=0,tr=0;static double st[MO],pass[MO],early[MO],gap[MO][n];int cnt[MO]={0},truth=0;
 for(int k=0;k<n;k++){double o[5]={0},d[5],l=0;o[2]=-22;for(int j=0;j<DIM;j++)d[j]=(j==2?0:(2*u()-1)*sp*(j>2?.2:1))-o[j];
  for(int j=0;j<DIM;j++)l+=d[j]*d[j];l=sqrt(l);for(int j=0;j<DIM;j++)d[j]/=l;
  double tg=1e9;for(double t=22-1.8*R;t<22+1.8*R;t+=.0004){if(t<0)continue;double p[5];for(int j=0;j<DIM;j++)p[j]=o[j]+t*d[j];if(inside(p)){tg=t;break;}}
  if(tg>1e8)continue;truth++;
  for(int m=0;m<MO;m++){double t=0;int c=0;for(;c<5000&&t<45;){double p[5];for(int j=0;j<DIM;j++)p[j]=o[j]+t*d[j];Orb b;orbit(p,&b);c++;double e=est(&b),q=e;
    if(m==0)q=e>0?best(&b,e):0;if(m==2)q=b.x[N]/b.w[N];if(m>=3){int n4=m==3?4:8;double f=0;for(int j=n4;j>=1;j--)if(passes(e*j/n4,&b)>=0){f=(double)j/n4;break;}if(f==0){fb++;f=1./n4;while(f>1e-9&&passes(e*f,&b)<0)f*=.5;}q=e*f;tr++;}if(q<1e-4*fmax(t,.1))break;t+=q;}
   st[m]+=c;if(t>tg+1e-9)pass[m]++;gap[m][cnt[m]++]=tg-t;}}
 printf("%dD s=%.1f m=%.2f R=%.0f, %d rays with a known surface point\n",DIM,S,M,R,truth);
 for(int m=0;m<MO;m++){qsort(gap[m],cnt[m],8,cmp);printf("  %-19s steps %5.0f  went past it %5.1f%%  distance short of it: median %.4f p90 %.4f\n",nm[m],st[m]/truth,100*pass[m]/truth,gap[m][cnt[m]/2],gap[m][cnt[m]*9/10]);}printf("  tries exhausted: %.2f%% of steps\n",100.*fb/tr);}
