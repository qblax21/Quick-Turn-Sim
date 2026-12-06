// SPDX-License-Identifier: Apache-2.0
// Ground surfaces (D-180): a detail texture per surface sampled twice at two
// scales and angles in world XZ, so the repeat does not show; a broad
// variation texture over tens of metres; a normal map from the same noise;
// roughness that varies with the detail. Textures are generated at start-up
// (world.gd), nothing loaded from disk. Mapped from world XZ, so meshes need
// no UVs or tangents; slopes stretch it a little (1.15 times at 30 degrees).
shader_type spatial;
render_mode cull_disabled;

uniform vec4 base_color : source_color = vec4(1.0);
uniform bool use_vertex_color = false;
uniform sampler2D detail_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D detail_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D macro : hint_default_white, filter_linear_mipmap, repeat_enable;
// Repeats per metre of the detail texture, and of the broad variation.
uniform float detail_scale = 0.5;
uniform float macro_scale = 0.03;
// How far the broad variation moves the brightness (0 none).
uniform float macro_strength = 0.3;
uniform float normal_strength = 0.6;
uniform float roughness_base = 0.9;
uniform float roughness_spread = 0.1;

varying vec3 world_pos;
varying vec3 world_normal;

// The second sample: 2.7 times finer, turned by about 37 degrees.
const mat2 TURN = mat2(vec2(0.8, 0.6), vec2(-0.6, 0.8));
const float FINE = 2.7;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	if (use_vertex_color) {
		// Vertex colours are given in sRGB, as StandardMaterial3D's
		// vertex_color_is_srgb takes them.
		COLOR.rgb = mix(pow((COLOR.rgb + vec3(0.055)) * (1.0 / 1.055), vec3(2.4)),
			COLOR.rgb * (1.0 / 12.92), lessThan(COLOR.rgb, vec3(0.04045)));
	} else {
		COLOR = vec4(1.0);
	}
}

void fragment() {
	vec2 uv = world_pos.xz * detail_scale;
	vec2 uv_fine = TURN * uv * FINE;
	vec3 coarse = texture(detail_albedo, uv).rgb;
	vec3 fine = texture(detail_albedo, uv_fine).rgb;
	// The fine sample modulates the coarse one around 1, keeping its mean.
	vec3 grain = coarse * (0.65 + 0.7 * fine);
	float broad = texture(macro, world_pos.xz * macro_scale).r;
	float shade = mix(1.0, 0.55 + 0.9 * broad, macro_strength);
	ALBEDO = base_color.rgb * COLOR.rgb * grain * shade;

	vec2 n1 = texture(detail_normal, uv).xy * 2.0 - 1.0;
	vec2 n2 = texture(detail_normal, uv_fine).xy * 2.0 - 1.0;
	// The fine sample's slope turned back into world axes.
	n2 = transpose(TURN) * n2;
	vec2 slope = (n1 + n2 * 0.7) * normal_strength;
	vec3 up = normalize(world_normal);
	vec3 along_x = normalize(vec3(1.0, 0.0, 0.0) - up * up.x);
	vec3 along_z = normalize(cross(along_x, up));
	vec3 n = normalize(up + along_x * slope.x + along_z * slope.y);
	if (!FRONT_FACING) {
		n = -n;
	}
	NORMAL = normalize((VIEW_MATRIX * vec4(n, 0.0)).xyz);
	ROUGHNESS = clamp(roughness_base + roughness_spread * (1.0 - 2.0 * fine.g), 0.0, 1.0);
}
