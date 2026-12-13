// Animated tubular knot. Perspective projection, depth buffer and a studio reflection map.
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <vector>
using namespace std;
constexpr double TAU=6.283185307179586;
struct V {
    double x,y,z;
    V operator+(V b)const{return {x+b.x,y+b.y,z+b.z};}
    V operator-(V b)const{return {x-b.x,y-b.y,z-b.z};}
    V operator*(double s)const{return {x*s,y*s,z*s};}
    V cross(V b)const{return {y*b.z-z*b.y,z*b.x-x*b.z,x*b.y-y*b.x};}
    double dot(V b)const{return x*b.x+y*b.y+z*b.z;}
    V unit()const{return *this*(1./sqrt(dot(*this)+1.e-12));}
    V rz(double a)const{return {x*cos(a)-y*sin(a),y*cos(a)+x*sin(a),z};}
    V rx(double a)const{return {x,y*cos(a)-z*sin(a),z*cos(a)+y*sin(a)};}
};
double sat(double a){return clamp(a,0.,1.);}
V lerp(V a,V b,double k){return a+(b-a)*sat(k);}
// Broad softbox lighting on satin glass. Deeper folds pick up a cool tint.
V color(V n,V p){
    V eye=(V{0,0,10}-p).unit();
    double facing=abs(n.dot(eye));
    V r=n*(2*n.dot(eye))-eye;
    double light=.51+.49*n.dot({-.44,-.76,.47});
    double depth=sat(.5+.36*p.z);
    V col=lerp({103,134,182},{250,251,255},.08+.76*light+.19*depth);
    double rim=pow(1-facing,2.4);
    col=lerp(col,{173,198,238},.52*rim);
    col=lerp(col,{255,249,238},.4*sat(-r.x-.35*r.y)*light);
    col=lerp(col,{255,255,255},.84*pow(sat(-.85*r.y+.48*r.z),5));
    col=lerp(col,{255,255,255},.8*pow(1-facing,8));
    return col;
}
const int N=1152,U=580,A=162;
vector<float> depth(N*N);
vector<unsigned char> rgba(N*N*4);
struct Vertex {V p,n,world;};
Vertex mesh[U][A];
void tri(Vertex a,Vertex b,Vertex c){
    V v=b.p-a.p,w=c.p-a.p;
    double D=v.x*w.y-v.y*w.x;
    if(abs(D)<1e-5)return;
    int left=max(0,int(min({a.p.x,b.p.x,c.p.x}))),right=min(N-1,int(max({a.p.x,b.p.x,c.p.x})));
    int top=max(0,int(min({a.p.y,b.p.y,c.p.y}))),bottom=min(N-1,int(max({a.p.y,b.p.y,c.p.y})));
    V bc=b.n-a.n,cc=c.n-a.n,ab=b.world-a.world,ac=c.world-a.world;
    for(int y=top;y<=bottom;y++)for(int x=left;x<=right;x++){
        double i=((x-a.p.x)*w.y-(y-a.p.y)*w.x)/D,j=((y-a.p.y)*v.x-(x-a.p.x)*v.y)/D;
        if(i<0||j<0||i+j>1)continue;
        int k=y*N+x; double z=a.p.z+i*v.z+j*w.z;
        if(z<=depth[k])continue;
        depth[k]=z;V rgb=color((a.n+bc*i+cc*j).unit(),a.world+ab*i+ac*j);
        auto ptr=&rgba[k*4];
        ptr[0]=clamp(rgb.x,0.,255.);ptr[1]=clamp(rgb.y,0.,255.);ptr[2]=clamp(rgb.z,0.,255.);ptr[3]=255;
    }
}
int main(int argc,char**argv){
    if(argc!=3)return 1;
    for(int frame=atoi(argv[1]);frame<atoi(argv[2]);frame++){
        fill(depth.begin(),depth.end(),-100.f);fill(rgba.begin(),rgba.end(),0);
        double s=TAU*frame/200.;
        auto curve=[=](double t){
            double h=1.38+.58*cos(3*t+.29*sin(2*s));
            return V{h*cos(2*t),h*sin(2*t),.70*sin(3*t)}.rz(.62+s).rx(.68*sin(s)+.1).rz(.35*sin(2*s));
        };
        for(int i=0;i<U;i++){
            double u=TAU*i/U;V p=curve(u),t=(curve(u+.001)-curve(u-.001)).unit();
            V a=t.cross({0,0,1}).unit(),b=t.cross(a).unit();
            for(int j=0;j<A;j++){
                double v=TAU*j/A;
                V n=a*cos(v)+b*sin(v);
                double f=3*v+6*u+2*s;
                V pos=p+n*(.457+.058*sin(3*u-2*s)+.024*sin(f));
                V normal=(n+(a*sin(v)-b*cos(v))*(.155*cos(f))+t*(.035*cos(3*u-2*s))).unit();
                double scale=N*.178*10/(10-pos.z);
                mesh[i][j]={{N*.5+pos.x*scale,N*.5+pos.y*scale,pos.z},normal,pos};
            }
        }
        for(int i=0;i<U;i++)for(int j=0;j<A;j++){
            int l=(i+1)%U,k=(j+1)%A;
            tri(mesh[i][j],mesh[l][j],mesh[i][k]);tri(mesh[l][j],mesh[l][k],mesh[i][k]);
        }
        char name[64];snprintf(name,sizeof(name),"chrome-%03d.rgba",frame);
        FILE*fp=fopen(name,"wb");if(!fp)return 2;
        fwrite(rgba.data(),1,rgba.size(),fp);fclose(fp);
    }
}
