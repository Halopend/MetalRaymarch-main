/* Do the levers pay? Counts Mandelbox iterations per pixel, the unit of work of a march, for a
   crop of a 1080p image. cc -O3 levers.c -lm && ./a.out <scale> <inner radius squared> <bailout> <iterations> */
#include <stdio.h>
#include <stdlib.h>
#include <math.h>
static double S,M,R;static int N;static long work;
static double sf(double r){return fmax(1,1/fmax(r*r,M));}
typedef struct{double x[3];}V;
static double len(const double*a){return sqrt(a[0]*a[0]+a[1]*a[1]+a[2]*a[2]);}
static double iter(double*x,const double*p,double*r){double b[3];for(int j=0;j<3;j++)b[j]=2*fmax(-1,fmin(x[j],1))-x[j];*r=len(b);double c=sf(*r);for(int j=0;j<3;j++)x[j]=S*c*b[j]+p[j];work++;return c;}
/* usual estimate; early: stop once far outside */
static double est(const double*p,int early){double x[3]={p[0],p[1],p[2]},w=1,r,e=len(p)-R;for(int i=0;i<N;i++){double c=iter(x,p,&r);w=fabs(S)*c*w+1;double l=len(x);e=fmax(e,(l-R)/w);if(early&&l>50*R)break;}return e;}
/* proven: four proposals side by side, 2,1,1/2,1/4 of the hint; stops as soon as the largest passes */
static double proven(const double*p,double hint){for(int round=0;round<40;round++){double x[3]={p[0],p[1],p[2]},d[4],q[4],r,best=0;for(int k=0;k<4;k++)q[k]=d[k]=hint*2/(1<<k);
  double l=len(x);for(int k=0;k<4;k++)if(l-q[k]>R)best=fmax(best,d[k]);
  for(int i=0;i<N&&best<d[0];i++){iter(x,p,&r);l=len(x);double c=sf(r);for(int k=0;k<4;k++){q[k]=fabs(S)*sqrt(c*sf(fmax(r-q[k],0)))*q[k]+d[k];if(l-q[k]>R)best=fmax(best,d[k]);}if(l>1e8)break;}
  if(best>0)return best;hint/=16;if(hint<1e-9)return 0;}return 0;}
enum{W=128};static double pix=.6/1080,ox,oy,Zc=-22;static double depth[W*W];static int kind,early;static double omega;
static void dir(double px,double py,double*d){d[0]=ox+px*pix;d[1]=oy+py*pix;d[2]=1;double l=len(d);for(int j=0;j<3;j++)d[j]/=l;}
static double measure(const double*p,double*hint){double e=kind?proven(p,*hint):est(p,early);if(e>0)*hint=e;return e;}
static void single(int x,int y,double t,double hint){double d[3],prev=0,step=0;dir(x+.5,y+.5,d);double om=omega;for(int n=0;n<4000&&t<45;n++){double p[3]={t*d[0],t*d[1],Zc+t*d[2]},e=measure(p,&hint);
  if(om>1&&n&&e+prev<step){t-=step-prev;step=prev;om=1;continue;}  /* the two balls do not overlap: go back */
  if(e<.5*pix*t)break;prev=e;step=e*om;t+=step;}depth[y*W+x]=t;}
static void node(int x,int y,int s,double t,double hint){if(s==1){single(x,y,t,hint);return;}double d[3];dir(x+s*.5,y+s*.5,d);
  for(int n=0;n<4000&&t<45;n++){double p[3]={t*d[0],t*d[1],Zc+t*d[2]},e=measure(p,&hint),rho=s*.7072*pix*t;if(e<4*rho)break;t+=e-rho;}
  for(int k=0;k<4;k++)node(x+(k&1)*s/2,y+(k>>1)*s/2,s/2,t,hint);}
int main(int c,char**v){S=atof(v[1]);M=atof(v[2]);R=atof(v[3]);N=atoi(v[4]);double sp=S==3?.12:.22;
 struct{const char*n;int kind,early;double om;int share;}C[]={{"usual, every ray alone",0,0,1,0},{"usual, stop when escaped",0,1,1,0},{"usual + long steps 1.6",0,1,1.6,0},{"usual + shared rays",0,1,1,1},{"usual + both",0,1,1.6,1},
  {"proven, every ray alone",1,0,1,0},{"proven + long steps 1.6",1,0,1.6,0},{"proven + shared rays",1,0,1,1},{"proven + both",1,0,1.6,1}};
 enum{K=9,T=6};double sum[K]={0},off[K]={0};static double ref[W*W];
 for(int t=0;t<T;t++){srand48(t+3);ox=(2*drand48()-1)*sp;oy=(2*drand48()-1)*sp;
  kind=0;early=1;omega=1;double sv=pix;for(int i=0;i<W*W;i++)single(i%W,i/W,0,5);for(int i=0;i<W*W;i++)ref[i]=depth[i];pix=sv;
  for(int k=0;k<K;k++){kind=C[k].kind;early=C[k].early;omega=C[k].om;work=0;if(C[k].share)for(int y=0;y<W;y+=16)for(int x=0;x<W;x+=16)node(x,y,16,0,5);else for(int i=0;i<W*W;i++)single(i%W,i/W,0,5);
   sum[k]+=work/(double)(W*W*T);int o=0;for(int i=0;i<W*W;i++)if(fabs(depth[i]-ref[i])>ref[i]*.01)o++;off[k]+=o/(double)(W*W*T);}}
 printf("scale %.1f, inner %.2f, %d iterations\n",S,M,N);for(int k=0;k<K;k++)printf("  %-26s %7.1f iterations/pixel  %5.2fx less than today  %5.2f%% of pixels differ by >1%% in depth from the usual march\n",C[k].n,sum[k],sum[0]/sum[k],100*off[k]);}
