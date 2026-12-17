// 仿真翻頁著色器。
// 原始版本：flutter_page_curl 0.1.0（MIT License, Copyright (c) 2026 Nghi Nguyen）
// https://github.com/Nghi-NV/flutter_page_curl
// 修改：依實際長寬比計算（捲曲是圓柱、不會被壓扁）；紙張背面改成「透出淡淡反字的紙」；
//       支援雙頁並排（uSpine = 0.5）：只有右半頁捲起，背面是下一面的左頁。
#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;          // 畫面大小（像素）
uniform vec2 uCurlPos;       // 捲曲軸位置（0～1）
uniform vec2 uCurlDir;       // 捲曲方向（0～1 座標）
uniform float uRadius;       // 圓柱半徑（以寬度為 1）
uniform float uShadowWidth;  // 陰影寬度
uniform float uBackOpacity;  // 單頁時背面透出的字有多淡（0～1，越大越淡）
uniform float uReverse;      // 1 = 往前翻（從左邊捲起），0 = 往後翻
uniform float uSpine;        // 0 = 單頁；0.5 = 雙頁並排（書脊在中間）

uniform sampler2D uCurrentPage;
uniform sampler2D uNextPage;

out vec4 fragColor;

const float M_PI = 3.14159265359;

float asp;

// 鏡像空間（往前翻時左右對調）→ 貼圖座標
vec2 tex(vec2 p) {
    float x = uReverse > 0.5 ? 1.0 - p.x : p.x;
    return vec2(x, p.y / asp);
}

bool inPage(vec2 p) {
    return p.x >= uSpine && p.x <= 1.0 && p.y >= 0.0 && p.y <= asp;
}

vec4 paper() {
    // 頁面角落通常是紙色
    vec4 a = texture(uCurrentPage, vec2(0.015, 0.015));
    vec4 b = texture(uCurrentPage, vec2(0.985, 0.015));
    vec4 c = texture(uCurrentPage, vec2(0.015, 0.6));
    return (a + b + c) / 3.0;
}

// 捲起那張紙的背面
vec4 backAt(vec2 p) {
    if (uSpine > 0.0) {
        // 雙頁：右頁的背面就是下一面的左頁（沿書脊對稱）
        vec4 c = texture(uNextPage, tex(vec2(2.0 * uSpine - p.x, p.y)));
        c.rgb *= 0.96;
        return c;
    }
    // 單頁：紙的背面，透出淡淡的反字
    vec4 c = texture(uCurrentPage, tex(p));
    vec4 pp = paper();
    return vec4(mix(c.rgb, pp.rgb, clamp(uBackOpacity, 0.0, 1.0)) * 0.97, 1.0);
}

// 沒被紙蓋住的地方：書脊左邊是目前的左頁，右邊是翻開後的下一頁
vec4 baseAt(vec2 p) {
    if (p.x < uSpine) return texture(uCurrentPage, tex(p));
    return texture(uNextPage, tex(p));
}

void main() {
    vec2 fragCoord = FlutterFragCoord().xy;
    asp = uSize.y / uSize.x;
    vec2 uv = fragCoord / uSize;
    if (uReverse > 0.5) uv.x = 1.0 - uv.x;
    vec2 P = vec2(uv.x, uv.y * asp);

    vec2 dir = vec2(uCurlDir.x, uCurlDir.y * asp);
    if (uReverse > 0.5) dir.x = -dir.x;
    if (length(dir) < 0.0001) dir = vec2(1.0, 0.0);
    dir = normalize(dir);

    vec2 curl = vec2(uReverse > 0.5 ? 1.0 - uCurlPos.x : uCurlPos.x, uCurlPos.y * asp);

    // 片段到捲曲軸的距離（沿方向）
    float d = dot(P - curl, dir);
    float r = uRadius;
    vec2 linePoint = P - d * dir;

    vec4 color;
    float shade = 1.0;

    if (d > r) {
        // 紙已經捲走的地方：看到下面那頁，靠近捲邊有陰影
        color = baseAt(P);
        float s = d - r;
        float w = uShadowWidth * r * 4.0;
        if (P.x >= uSpine && s < w) shade = mix(0.72, 1.0, clamp(s / w, 0.0, 1.0));
    } else if (d > 0.0) {
        // 圓柱上
        float theta = asin(clamp(d / r, -1.0, 1.0));
        vec2 p1 = linePoint + dir * (theta * r);
        vec2 p2 = linePoint + dir * ((M_PI - theta) * r);
        if (inPage(p2)) {
            color = backAt(p2);
            shade = mix(0.82, 1.0, clamp(theta / (M_PI * 0.5), 0.0, 1.0));
        } else if (inPage(p1)) {
            color = texture(uCurrentPage, tex(p1));
            // 圓柱正面越接近側邊越暗
            shade = mix(1.0, 0.86, clamp(theta / (M_PI * 0.5), 0.0, 1.0));
        } else {
            color = baseAt(P);
            float w = uShadowWidth * r * 4.0;
            if (P.x >= uSpine) shade = mix(0.72, 1.0, clamp((r - d) / w, 0.0, 1.0));
        }
    } else {
        // 捲曲軸後面：可能是捲過來的紙背，也可能是還平放的目前頁
        vec2 p = linePoint + dir * (M_PI * r - d);
        if (inPage(p)) {
            color = backAt(p);
            // 背面靠近捲曲軸處有一點陰影
            shade = mix(0.85, 1.0, clamp(-d / (r * 1.5), 0.0, 1.0));
        } else {
            color = texture(uCurrentPage, tex(P));
        }
    }

    color.rgb *= shade;
    fragColor = vec4(color.rgb, 1.0);
}
