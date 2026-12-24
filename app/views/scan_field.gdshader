shader_type canvas_item;
render_mode unshaded;

uniform sampler2D photo : source_color, filter_linear, repeat_disable;
uniform vec2 aspect = vec2(0.0);
uniform vec2 bounds;
uniform vec4 ink : source_color;
uniform vec4 copper : source_color;
uniform float seconds;
uniform float reveal;
uniform bool still;

float hash(vec2 p) {
	vec3 v = fract(p.xyx * vec3(.1031, .1030, .0973));
	v += dot(v, v.yzx + 33.33);
	return fract((v.x + v.y) * v.z);
}

void fragment() {
	float opacity = COLOR.a;
	float t = seconds;
	vec2 p = (UV - .5) * bounds;
	float pitch = clamp(bounds.y / 77., 3.6, 10.);
	vec2 cell = floor(p / pitch) + .5;
	vec2 q = cell * pitch / bounds.y;
	float d = length(q);
	float seed = hash(cell);
	float angle = atan(q.y,q.x);
	float ripple = sin(26.*d - 2.35*t + 1.6*sin(angle*3. + t));
	float halo = 1. - smoothstep(.27,.52,d);
	float wave = .5+.5*ripple;
	float radius = .07 + .065*wave;
	float alpha = halo * (.09+.21*seed);
	vec3 tone = ink.rgb;
	float fill = 0.;
	vec2 drift = vec2(cos(angle),sin(angle)) * ripple * .14;
	if (aspect.x == 0.) {
		// The camera is still finding a subject. A breathing, rippled aperture.
		float r = .198 + .028*sin(t*1.65) + .031*sin(angle*3.+t) + .019*cos(angle*5.-1.7*t);
		float pulse = exp(-43.*abs(d-r));
		float core = 1.-smoothstep(.02,r+.07,d);
		radius += (.27*core + .29*pulse)*(.6+.4*wave);
		alpha += (.7*core + .8*pulse)*(.66+.34*seed);
		tone = mix(tone, copper.rgb, pulse*.96);
	} else {
		vec2 uv = q / aspect + .5;
		vec4 sample_color = texture(photo,uv);
		float mask = sample_color.a * float(all(lessThan(abs(uv-.5),vec2(.5))));
		// A travelling band of ink resolves the dots into the actual camera pixels.
		float x = q.x + .22*q.y + .04*sin(10.*q.y+t);
		float front = (reveal*1.75-.88) - x + (seed-.5)*.26;
		float settled = smoothstep(-.18,.18,front);
		float beam = .59*sin(t*.89-1.55) - x;
		float light = exp(-18.*abs(beam));
		float solid = still ? .62 : smoothstep(-.1,.34,beam)*.72;
		float weight = dot(sample_color.rgb,vec3(.299,.587,.114));
		float density = .47-.18*weight;
		radius = mix(radius, mix(density,.57,solid), mask*settled);
		tone = mix(tone, mix(ink.rgb,sample_color.rgb,.67+solid*.33),mask);
		tone = mix(tone,copper.rgb,(still ? 0. : light)*(.76*mask+.16));
		alpha = mix(alpha,1.,mask*settled);
		fill = solid*settled;
		drift *= 1.-mask;
		drift += (1.-settled)*vec2(seed-.5,cos(seed*22.)*.3);
	}
	vec2 delta = p/pitch-cell-drift;
	float dot_alpha = 1.-smoothstep(radius-.09,radius+.09,length(delta));
	vec4 result = vec4(tone,clamp(alpha,0.,1.)*dot_alpha);
	if (fill > 0.) {
		vec2 uv = p/bounds.y/aspect+.5;
		vec4 texel = texture(photo,uv);
		texel.a *= float(all(lessThan(abs(uv-.5),vec2(.5))));
		result = mix(result,texel,fill);
	}
	COLOR = vec4(result.rgb, result.a*opacity);
}
