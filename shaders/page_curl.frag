// 仿真翻頁著色器（類 iOS UIPageViewController 實體書頁捲曲）。
// 支援單頁（uSpine = 0）與雙頁並排書脊裝訂（uSpine = 0.5）：
// - 真實 3D 圓柱光影（弧面高光＋柱面曲率陰影＋摺痕微陰影）
// - 雙側柔和投影（圓柱投射到底頁＋翻過紙背外緣投射到底頁）
// - 紙張斜邊反鋸齒平滑混合
// - 雙頁模式書脊中縫陰影，背面顯示下一頁的另一半
#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;          // 畫面大小（像素）
uniform vec2 uCurlPos;       // 捲曲軸位置（0～1）
uniform vec2 uCurlDir;       // 捲曲方向（0～1 座標）
uniform float uRadius;       // 圓柱半徑（以寬度為 1，隨進度動態變化）
uniform float uShadowWidth;  // 陰影強度／寬度係數（建議 1.0）
uniform float uBackOpacity;  // 單頁時背面透出的字有多淡（0～1，越大越淡）
uniform float uReverse;      // 1 = 往前翻（從左邊捲起），0 = 往後翻
uniform float uSpine;        // 0 = 單頁；0.5 = 雙頁並排（書脊在中間）

uniform sampler2D uCurrentPage;
uniform sampler2D uNextPage;

out vec4 fragColor;

const float M_PI = 3.14159265359;

// 鏡像空間（往前翻時左右對調）→ 貼圖座標
vec2 toTex(vec2 p, float asp) {
    float x = uReverse > 0.5 ? 1.0 - p.x : p.x;
    return clamp(vec2(x, p.y / asp), vec2(0.0), vec2(1.0));
}

// 紙張內部遮罩（帶 1.5px 抗鋸齒，消除斜角翻頁鋸齒）
float pageAlpha(vec2 p, float asp) {
    float e = max(1.5 / max(uSize.x, 1.0), 0.0005);
    float ax = smoothstep(uSpine - e, uSpine + e, p.x) *
               (1.0 - smoothstep(1.0 - e, 1.0 + e, p.x));
    float ay = smoothstep(-e, e, p.y) *
               (1.0 - smoothstep(asp - e, asp + e, p.y));
    return ax * ay;
}

// 點 p 超出紙張邊界的距離（0 表示在紙內）
float pageOutDist(vec2 p, float asp) {
    float dx = max(uSpine - p.x, p.x - 1.0);
    float dy = max(-p.y, p.y - asp);
    return length(max(vec2(dx, dy), vec2(0.0)));
}

// 取樣紙張底色（單頁背面用，自動適配日夜間背景）
vec3 samplePaper() {
    vec3 a = texture(uCurrentPage, vec2(0.015, 0.015)).rgb;
    vec3 b = texture(uCurrentPage, vec2(0.985, 0.015)).rgb;
    vec3 c = texture(uCurrentPage, vec2(0.015, 0.60)).rgb;
    return (a + b + c) / 3.0;
}

// 雙頁書脊中縫的淡淡裝訂陰影（隨圓柱半徑淡入淡出，靜止切換不閃爍）
float spineGutter(vec2 p, float r) {
    if (uSpine <= 0.0) return 1.0;
    float gw = 0.028;
    float dist = abs(p.x - uSpine);
    float t = clamp(dist / gw, 0.0, 1.0);
    float strength = clamp(r * 16.0, 0.0, 1.0) * 0.09;
    return 1.0 - strength * pow(1.0 - t, 2.0);
}

// 捲起那張紙的背面顏色
vec3 backAt(vec2 p, float asp) {
    if (uSpine > 0.0) {
        // 雙頁：右頁的背面就是下一面的左頁（沿書脊對稱）
        vec2 bp = vec2(2.0 * uSpine - p.x, p.y);
        vec3 c = texture(uNextPage, toTex(bp, asp)).rgb;
        return c * 0.985;
    }
    // 單頁：薄紙背面，透出淡淡的反字
    vec3 c = texture(uCurrentPage, toTex(p, asp)).rgb;
    vec3 pp = samplePaper();
    return mix(c, pp, clamp(uBackOpacity, 0.0, 1.0)) * 0.975;
}

// 沒被捲紙蓋住的底層頁面：書脊左邊是目前左頁，書脊右邊是下一頁
vec3 baseAt(vec2 p, float asp, float r) {
    vec3 col = p.x < uSpine
        ? texture(uCurrentPage, toTex(p, asp)).rgb
        : texture(uNextPage, toTex(p, asp)).rgb;
    return col * spineGutter(p, r);
}

// 3D 圓柱背面（上層弧面）光影：弧面柔和高光＋柱面曲率陰影＋內側微摺痕
vec3 shadeCylBack(vec3 col, float theta, float u) {
    // 柱面明暗：頂部最亮，往外緣（theta → pi/2）自然變暗
    float cyl = 0.78 + 0.23 * cos(theta * 0.92);
    // 靠近捲軸內側（u → 0）的淡淡摺痕陰影
    float crease = mix(0.89, 1.0, smoothstep(0.0, 0.30, u));
    // 紙張弧面柔和高光（在肩部微提亮，夜間深色背景也能看出立體紙捲）
    float specWave = max(0.0, sin(theta * 1.15 + 0.32));
    float spec = pow(specWave, 5.0) * 0.075;
    return clamp(col * (cyl * crease) + vec3(spec), 0.0, 1.0);
}

// 3D 圓柱正面（下層弧面）光影
vec3 shadeCylFront(vec3 col, float theta) {
    float t = clamp(theta / (M_PI * 0.5), 0.0, 1.0);
    float s = mix(1.0, 0.74, pow(t, 1.35));
    return col * s;
}

void main() {
    vec2 fragCoord = FlutterFragCoord().xy;
    float asp = uSize.y / max(uSize.x, 1.0);
    vec2 uv = fragCoord / max(uSize, vec2(1.0));
    if (uReverse > 0.5) uv.x = 1.0 - uv.x;
    vec2 P = vec2(uv.x, uv.y * asp);

    vec2 dir = vec2(uCurlDir.x, uCurlDir.y * asp);
    if (uReverse > 0.5) dir.x = -dir.x;
    if (length(dir) < 0.0001) dir = vec2(1.0, 0.0);
    dir = normalize(dir);

    vec2 curl = vec2(uReverse > 0.5 ? 1.0 - uCurlPos.x : uCurlPos.x, uCurlPos.y * asp);

    float d = dot(P - curl, dir);
    float r = max(uRadius, 0.0008);
    vec2 linePoint = P - d * dir;

    // 陰影強度隨半徑收斂（紙張貼平時陰影自然消失）
    float rScale = clamp(r / 0.025, 0.0, 1.0) * clamp(uShadowWidth, 0.0, 1.5);
    float rightShadowW = max(r * 2.3 + 0.012, 0.005);

    vec3 outColor;

    if (d > r) {
        // 紙已捲走：露出下層頁面，加上圓柱投下的寬廣柔和陰影
        vec3 base = baseAt(P, asp, r);
        float s = d - r;
        float t = clamp(s / rightShadowW, 0.0, 1.0);
        float sh = 1.0 - (0.38 * rScale) * pow(1.0 - t, 2.2);
        // 雙頁時右側陰影主要落在右半頁（書脊右側）
        if (uSpine > 0.0 && P.x < uSpine) sh = 1.0;
        outColor = base * sh;
    } else if (d > 0.0) {
        // 圓柱範圍內（0 < d <= r）
        float u = clamp(d / r, 0.0, 1.0);
        float theta = asin(u);
        vec2 p1 = linePoint + dir * (theta * r);
        vec2 p2 = linePoint + dir * ((M_PI - theta) * r);

        // 最底層：露出的下一頁＋圓柱下方投影
        vec3 base = baseAt(P, asp, r);
        float tUnder = clamp((r - d) / rightShadowW, 0.0, 1.0);
        float underSh = 1.0 - (0.36 * rScale) * pow(1.0 - tUnder, 1.8);
        if (uSpine > 0.0 && P.x < uSpine) underSh = 1.0;
        vec3 col = base * underSh;

        // 中層：圓柱正面（若在紙內）
        float a1 = pageAlpha(p1, asp);
        if (a1 > 0.001) {
            vec3 frontCol = shadeCylFront(texture(uCurrentPage, toTex(p1, asp)).rgb, theta);
            col = mix(col, frontCol, a1);
        }

        // 上層：圓柱背面（若在紙內，抗鋸齒疊加）
        float a2 = pageAlpha(p2, asp);
        if (a2 > 0.001) {
            vec3 backCol = shadeCylBack(backAt(p2, asp), theta, u);
            col = mix(col, backCol, a2);
        }

        outColor = col;
    } else {
        // 捲曲軸左側（d <= 0）：已翻過去平鋪的紙背，或尚未捲到的目前頁
        vec2 pBack = linePoint + dir * (M_PI * r - d);

        // 底層是還沒被蓋住的目前頁（加上雙頁中縫陰影）
        vec3 under = texture(uCurrentPage, toTex(P, asp)).rgb * spineGutter(P, r);

        // 翻過來的紙張外緣在底層頁面上投下柔和邊緣陰影
        float outD = pageOutDist(pBack, asp);
        float backShadowW = max(r * 1.45 + 0.010, 0.005);
        if (outD > 0.0 && outD < backShadowW) {
            float bt = clamp(outD / backShadowW, 0.0, 1.0);
            float drop = 1.0 - (0.24 * rScale) * pow(1.0 - bt, 2.0);
            under *= drop;
        }

        float aBack = pageAlpha(pBack, asp);
        if (aBack > 0.001) {
            // 靠近捲軸處（-d 較小）柔和銜接圓柱內側摺痕陰影
            float backShade = mix(0.89, 1.0, smoothstep(0.0, max(r * 1.6, 0.005), -d));
            vec3 backCol = backAt(pBack, asp) * backShade * spineGutter(P, r);
            outColor = mix(under, backCol, aBack);
        } else {
            outColor = under;
        }
    }

    fragColor = vec4(clamp(outColor, 0.0, 1.0), 1.0);
}
