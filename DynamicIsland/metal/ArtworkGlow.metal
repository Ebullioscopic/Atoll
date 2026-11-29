//
//  ArtworkGlow.metal
//  DynamicIsland
//
//  Evens out the light the album artwork casts behind itself, so a dark
//  blue cover glows about as strongly as a red one, and a white one does not
//  glare. Each pixel keeps its hue and lightness, made more saturated in
//  Oklab; what changes is how much of it there is. A saturated blue cannot
//  be made lighter without turning pastel, so instead its glow is made
//  denser and wider, and a bright colour's thinner, until each looks about
//  equally strong.
//

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

namespace artwork_glow {

float3 toLinear(float3 c) {
    return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
}

float3 toSRGB(float3 c) {
    return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308);
}

float3 linearToOklab(float3 c) {
    float l = 0.4122214708 * c.r + 0.5363325363 * c.g + 0.0514459929 * c.b;
    float m = 0.2119034982 * c.r + 0.6806995451 * c.g + 0.1073969566 * c.b;
    float s = 0.0883024619 * c.r + 0.2817188376 * c.g + 0.6299787005 * c.b;
    l = pow(max(l, 0.0), 1.0 / 3.0);
    m = pow(max(m, 0.0), 1.0 / 3.0);
    s = pow(max(s, 0.0), 1.0 / 3.0);
    return float3(
        0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
        1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
        0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
    );
}

float3 oklabToLinear(float3 c) {
    float l = c.x + 0.3963377774 * c.y + 0.2158037573 * c.z;
    float m = c.x - 0.1055613458 * c.y - 0.0638541728 * c.z;
    float s = c.x - 0.0894841775 * c.y - 1.2914855480 * c.z;
    l = l * l * l;
    m = m * m * m;
    s = s * s * s;
    return float3(
        4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
        -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
        -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
    );
}

} // namespace artwork_glow

/// - targetLuminance: how bright, in relative luminance, every colour's
///   glow should look. A dark colour's glow is made denser to reach it, a
///   bright one's thinner.
/// - chromaBoost: how much more saturated the glow is than the art.
/// - maxGain: the most a dark colour's glow is thickened.
[[ stitchable ]] half4 artworkGlowTone(
    float2 position,
    half4 color,
    float targetLuminance,
    float chromaBoost,
    float maxGain
) {
    using namespace artwork_glow;

    float alpha = float(color.a);
    if (alpha <= 0.001) { return color; }

    // SwiftUI hands over premultiplied colour.
    float3 rgb = clamp(float3(color.rgb) / alpha, 0.0, 1.0);
    float3 lab = linearToOklab(toLinear(rgb));

    // More saturated, at the colour's own lightness, so blues and purples
    // stay vivid rather than being lightened into pastels. Out of gamut,
    // give up chroma rather than lightness or hue.
    float2 ab = lab.yz * chromaBoost;
    float3 linear = oklabToLinear(float3(lab.x, ab));
    for (int i = 0; i < 6 && (any(linear < 0.0) || any(linear > 1.0)); i++) {
        ab *= 0.8;
        linear = oklabToLinear(float3(lab.x, ab));
    }
    linear = clamp(linear, 0.0, 1.0);

    // Even out how strong the glow looks by how much of it there is, not by
    // its colour: a blue's light is thickened, a red's or a white's thinned.
    float luminance = dot(linear, float3(0.2126, 0.7152, 0.0722));
    float gain = clamp(pow(targetLuminance / max(luminance, 1e-4), 0.6), 0.0, maxGain);
    // Only colour is thickened: a grey or near-black is dim for want of
    // light, not because of its hue, and thickening it drew a grey outline
    // round dark covers. Bright greys and white are still thinned.
    float colourful = smoothstep(0.03, 0.12, length(ab));
    gain = mix(min(gain, 1.0), gain, colourful);
    float coverage = min(1.0, alpha * gain);

    return half4(half3(toSRGB(linear) * coverage), half(coverage));
}
