#version 320 es
precision highp float;
#include <flutter/runtime_effect.glsl>

// All geometry is in widget-local logical pixels. Two affine rows map it to
// the pane's cell in the shared image, including rotations and display scale.
uniform vec4 uMapX;
uniform vec4 uMapY;
uniform vec4 uClamp;
uniform vec4 uPills[6];
uniform vec4 uRadiusA;
uniform vec2 uRadiusB;
uniform vec4 uBlendA;
uniform vec2 uBlendB;
uniform float uCount;
uniform float uDepth;
uniform float uBevel;
uniform float uDispersion;
uniform float uSaturation;
uniform float uMagnify;
uniform float uBrightness;
uniform float uDebug;
// Legibility: > 0 dims bright backdrops under dark glass (white symbols stay
// readable over a white page); < 0 lifts dark backdrops under light glass.
uniform float uLegibility;
// Interior rectangle (left, top, right, bottom) deeper in than the bevel on a
// single-pill pane: pixels strictly inside it have rim == 0 and skip SDF,
// gradient and chromatic dispersion bit-for-bit identically.
uniform vec4 uInner;
uniform sampler2D uTexture;
out vec4 fragColor;

float slab(vec2 p, vec4 rect, float r) {
  vec2 halfSize = max(rect.zw * 0.5, vec2(0.001));
  r = min(r, min(halfSize.x, halfSize.y));
  vec2 q = abs(p - rect.xy - halfSize) - halfSize + r;
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}
float unionDistance(float a, float b, float k) {
  if (k <= 0.0001) return min(a, b);
  float h = clamp(0.5 + 0.5 * (b-a) / k, 0.0, 1.0);
  return mix(b,a,h) - k*h*(1.0-h);
}
float field(vec2 p) {
  float d = slab(p, uPills[0], uRadiusA.x);
  if (uCount > 1.5) d = unionDistance(d, slab(p,uPills[1],uRadiusA.y),uBlendA.y);
  if (uCount > 2.5) d = unionDistance(d, slab(p,uPills[2],uRadiusA.z),uBlendA.z);
  if (uCount > 3.5) d = unionDistance(d, slab(p,uPills[3],uRadiusA.w),uBlendA.w);
  if (uCount > 4.5) d = unionDistance(d, slab(p,uPills[4],uRadiusB.x),uBlendB.x);
  if (uCount > 5.5) d = unionDistance(d, slab(p,uPills[5],uRadiusB.y),uBlendB.y);
  return d;
}
vec2 uvAt(vec2 p) {
  vec3 v = vec3(p,1.0);
  return clamp(vec2(dot(v,uMapX.xyz),dot(v,uMapY.xyz)),uClamp.xy,uClamp.zw);
}
void main() {
  vec2 p=FlutterFragCoord().xy;
  vec2 center=uPills[0].xy + uPills[0].zw*0.5;
  vec2 base=center + (p-center)/(1.0+uMagnify);
  bool inner = uDebug < 0.5 && p.x > uInner.x && p.x < uInner.z && p.y > uInner.y && p.y < uInner.w;
  float rim = 0.0;
  vec4 color;
  if (inner) {
    color = texture(uTexture, uvAt(base));
  } else {
    float d=field(p);
    rim=clamp(1.0+d/max(0.1,uBevel),0.0,1.0);
    vec2 shift=vec2(0.0);
    if (rim > 0.0 && uDepth != 0.0) {
      vec2 g;
      if (uCount < 1.5) {
        vec2 delta = p - center;
        vec2 q = abs(delta) - uPills[0].zw*0.5 + uRadiusA.x;
        g = max(q.x,q.y) > 0.0 ? max(q,0.0) * sign(delta) :
            (q.x > q.y ? vec2(sign(delta.x),0.0) : vec2(0.0,sign(delta.y)));
      } else {
        g=vec2(field(p+vec2(0.5,0))-field(p-vec2(0.5,0)),
            field(p+vec2(0,0.5))-field(p-vec2(0,0.5)));
      }
      float slope=1.0-sqrt(max(0.0,1.0-rim*rim));
      shift=-g/max(length(g),0.0001)*smoothstep(0.0,1.0,slope)*uDepth;
    }
    color=texture(uTexture,uvAt(base+shift));
    if (rim > 0.0 && uDispersion > 0.0) {
      color.r=texture(uTexture,uvAt(base+shift*(1.0+rim*uDispersion))).r;
      color.b=texture(uTexture,uvAt(base+shift*(1.0-rim*uDispersion))).b;
    }
  }
  float luma=dot(color.rgb,vec3(0.2126,0.7152,0.0722));
  color.rgb=clamp(mix(vec3(luma),color.rgb,uSaturation)*uBrightness,vec3(0.0),vec3(color.a));
  if (uLegibility > 0.0) {
    color.rgb *= 1.0 - uLegibility * smoothstep(0.2, 1.0, luma / max(color.a, 0.001));
  } else if (uLegibility < 0.0) {
    color.rgb = mix(color.rgb, vec3(color.a), -uLegibility * (1.0 - smoothstep(0.0, 0.8, luma / max(color.a, 0.001))));
  }
  if(uDebug>1.5) color=vec4(vec3(rim),1.0);
  else if(uDebug>0.5) color=vec4(uvAt(p),0.0,1.0);
  fragColor=color;
}
