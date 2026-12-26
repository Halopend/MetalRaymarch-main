// Just enough of the Metal shading language, as C++, for check_ray_cast.py to
// compile RayCast.h and the transforms it mirrors. Not used by the app.
#pragma once
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <algorithm>
#include <random>
#include <vector>
#include <chrono>
#include <cstring>
#define FORCE_INLINE inline
#define thread
#define constant const
#define M_PI_F 3.14159265358979323846f
using std::min; using std::max; using std::sqrt; using std::floor; using std::ceil;
using std::round; using std::fabs; using std::fmod; using std::atan2; using std::log;
inline float abs(float a) { return std::fabs(a); }
inline float clamp(float x, float a, float b) { return std::min(std::max(x, a), b); }
inline int clamp(int x, int a, int b) { return std::min(std::max(x, a), b); }
inline float mix(float a, float b, float t) { return a + (b - a) * t; }
inline float sincos(float a, float& c) { c = std::cos(a); return std::sin(a); }
inline float sign(float a) { return a > 0 ? 1.0f : a < 0 ? -1.0f : 0.0f; }
struct bool2 { bool x, y; };
struct bool3 { bool x, y, z; };
inline bool all(bool2 b) { return b.x && b.y; }
inline bool3 operator&&(bool3 a, bool3 b) { return {a.x && b.x, a.y && b.y, a.z && b.z}; }
struct float2 {
    float x, y;
    float2() : x(0), y(0) {}
    explicit float2(float s) : x(s), y(s) {}
    float2(float x_, float y_) : x(x_), y(y_) {}
};
#define OP2(op) inline float2 operator op(float2 a, float2 b) { return float2(a.x op b.x, a.y op b.y); } \
    inline float2 operator op(float2 a, float b) { return float2(a.x op b, a.y op b); } \
    inline float2 operator op(float a, float2 b) { return float2(a op b.x, a op b.y); }
OP2(+) OP2(-) OP2(*) OP2(/)
inline float2 operator-(float2 a) { return float2(-a.x, -a.y); }
inline float2& operator-=(float2& a, float2 b) { a = a - b; return a; }
inline bool2 operator==(float2 a, float b) { return {a.x == b, a.y == b}; }
inline float dot(float2 a, float2 b) { return a.x * b.x + a.y * b.y; }
inline float length(float2 a) { return std::sqrt(dot(a, a)); }
inline float2 abs(float2 a) { return float2(std::fabs(a.x), std::fabs(a.y)); }
inline float2 max(float2 a, float b) { return float2(std::max(a.x, b), std::max(a.y, b)); }
struct float3 {
    float x, y, z;
    float3() : x(0), y(0), z(0) {}
    explicit float3(float s) : x(s), y(s), z(s) {}
    float3(float x_, float y_, float z_) : x(x_), y(y_), z(z_) {}
    float2 xz() const { return float2(x, z); }
    float2 xy() const { return float2(x, y); }
};
#define OP3(op) inline float3 operator op(float3 a, float3 b) { return float3(a.x op b.x, a.y op b.y, a.z op b.z); } \
    inline float3 operator op(float3 a, float b) { return float3(a.x op b, a.y op b, a.z op b); } \
    inline float3 operator op(float a, float3 b) { return float3(a op b.x, a op b.y, a op b.z); }
OP3(+) OP3(-) OP3(*) OP3(/)
inline float3 operator-(float3 a) { return float3(-a.x, -a.y, -a.z); }
inline float3& operator+=(float3& a, float3 b) { a = a + b; return a; }
inline float3& operator-=(float3& a, float3 b) { a = a - b; return a; }
inline float3& operator*=(float3& a, float b) { a = a * b; return a; }
inline bool3 operator>(float3 a, float b) { return {a.x > b, a.y > b, a.z > b}; }
inline float dot(float3 a, float3 b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
inline float3 cross(float3 a, float3 b) {
    return float3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x);
}
inline float length(float3 a) { return std::sqrt(dot(a, a)); }
inline float3 normalize(float3 a) { return a / length(a); }
inline float3 abs(float3 a) { return float3(std::fabs(a.x), std::fabs(a.y), std::fabs(a.z)); }
inline float3 fabs(float3 a) { return abs(a); }
inline float3 round(float3 a) { return float3(std::round(a.x), std::round(a.y), std::round(a.z)); }
inline float3 fmod(float3 a, float b) { return float3(std::fmod(a.x, b), std::fmod(a.y, b), std::fmod(a.z, b)); }
inline float3 max(float3 a, float b) { return float3(std::max(a.x, b), std::max(a.y, b), std::max(a.z, b)); }
inline float3 max(float3 a, float3 b) { return float3(std::max(a.x, b.x), std::max(a.y, b.y), std::max(a.z, b.z)); }
inline float3 clamp(float3 p, float3 a, float3 b) {
    return float3(clamp(p.x, a.x, b.x), clamp(p.y, a.y, b.y), clamp(p.z, a.z, b.z));
}
inline float3 mix(float3 a, float3 b, float t) { return a + (b - a) * t; }
inline float3 mix(float3 a, float3 b, float3 t) { return a + (b - a) * t; }
inline float3 select(float3 a, float3 b, bool3 c) { return float3(c.x ? b.x : a.x, c.y ? b.y : a.y, c.z ? b.z : a.z); }
struct float4 {
    float x, y, z, w;
    float4() : x(0), y(0), z(0), w(0) {}
    float4(float x_, float y_, float z_, float w_) : x(x_), y(y_), z(z_), w(w_) {}
    float4(float3 v, float w_) : x(v.x), y(v.y), z(v.z), w(w_) {}
};
struct float3x3 {
    float3 c0, c1, c2;   // columns, as in Metal
    float3x3() : c0(1, 0, 0), c1(0, 1, 0), c2(0, 0, 1) {}
    float3x3(float3 a, float3 b, float3 c) : c0(a), c1(b), c2(c) {}
};
inline float3 operator*(const float3x3& m, float3 v) { return m.c0 * v.x + m.c1 * v.y + m.c2 * v.z; }

// The engine pieces RayCast.h leans on, without baking.
#define kMaxSpaceWarpOps 8
#define kMaxSpaceWarpGroupIterations 16
#define kSpaceWarpGroupLengthMask 0xff
#define kSpaceWarpGroupIterationShift 8
#define kSpaceWarpGroupIterationMask 0xff
#define kSpaceWarpGroupMandelboxFeedback (1 << 16)
#define kSpaceWarpWideHead (1 << 17)
#define kSpaceWarpWideTail (1 << 18)
struct SpaceWarpOp {
    int type; float strength; float p1; float p2; float axisX; float axisY; float axisZ; int groupControl;
};
inline SpaceWarpOp bakedWarpOp(const SpaceWarpOp* table, int index) { return table[index]; }
inline int warpOpType(SpaceWarpOp op) { return op.type; }
