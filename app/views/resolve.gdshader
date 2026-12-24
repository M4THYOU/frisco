shader_type canvas_item;
render_mode unshaded;

// Draw over exactly the committed region. The same live pixels are sampled
// by the travelling points. Never copy a frame back to the CPU.
uniform sampler2D canvas : hint_screen_texture, repeat_disable, filter_linear;
uniform sampler2D previous : filter_linear, repeat_disable;
uniform bool bgra;
uniform float departure;
uniform vec2 bounds;
uniform float pitch;
uniform float progress;
uniform vec4 copper : source_color;
uniform vec4 paper : source_color;
uniform bool local_edit;

void fragment() {
	vec2 p = UV*bounds;
	vec2 cell = floor(p/pitch);
	vec2 center = (cell+.5)*pitch;
	vec2 delta = (p-center)/pitch;
	vec2 step_uv = vec2(dFdx(SCREEN_UV.x)/dFdx(p.x),dFdy(SCREEN_UV.y)/dFdy(p.y));
	vec2 sample_at = clamp(center,vec2(.5),bounds-.5);
	vec3 pixel = textureLod(canvas,SCREEN_UV+(sample_at-p)*step_uv,0.).rgb;
	float seed = fract(52.982*fract(dot(cell,vec2(.06711,.005837))));
	float track = .64*UV.x+.36*UV.y+.06*sin(UV.y*8.);
	float front = progress*1.65-.50*track-.14*seed;
	float solid = smoothstep(.47,.99,front);
	float arrive = smoothstep(.07,.55,front);
	vec3 ground = paper.rgb;
	if (local_edit) {
		// Use the region's own backdrop for dark artwork on a light Canvas.
		vec2 corner = SCREEN_UV + (vec2(1.)-p)*step_uv;
		ground = textureLod(canvas,corner,0.).rgb;
	}
	float weight = clamp(length(pixel-ground)*1.6,0.,1.);
	float beam = exp(-14.*abs(front-.53));
	float radius = (.09+.33*weight+.07*seed+.09*beam)*arrive;
	float dot_alpha = (1.-smoothstep(radius-.09,radius+.09,length(delta)))*arrive;
	vec3 tone = mix(pixel,copper.rgb,beam*.58);
	vec3 base = local_edit ? mix(ground,pixel,.18) : ground;
	vec3 result = mix(base,tone,dot_alpha);
	if (departure>0.) {
		vec3 old = textureLod(previous,UV,0.).rgb;
		float fade = smoothstep(.25+.38*seed,.99,departure);
		result = mix(result,bgra ? old.bgr : old,fade);
	}
	COLOR = vec4(result,1.-solid);
}
