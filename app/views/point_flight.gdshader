shader_type canvas_item;
render_mode unshaded;

uniform sampler2D canvas : hint_screen_texture, repeat_disable, filter_linear;
uniform sampler2D previous : filter_linear, repeat_disable;
uniform bool bgra;
uniform float departure;
uniform float seconds;
uniform vec2 grid;
uniform vec2 bounds;
uniform vec2 origin;
uniform vec2 screen_size;
uniform float progress;
uniform vec4 copper : source_color;
uniform vec4 paper : source_color;
varying vec2 target;
varying vec2 source;
varying float strength;
varying float warmth;

void vertex() {
	float id = float(INSTANCE_ID);
	vec2 seed = fract(id*vec2(.75487766,.56984029));
	vec2 cell = (vec2(mod(id,grid.x),floor(id/grid.x))+.5)/grid;
	vec2 dest = cell*bounds;
	target = (origin+dest)/screen_size;
	source = cell;
	float t = smoothstep(.35*seed.x,.61+.35*seed.x,progress);
	float angle = id*2.39996323+t*.8+seconds*.42;
	float r = (.145+.025*sin(angle*3.+seconds)+.014*cos(angle*5.-seconds)+.05*(seed.y-.5))*min(bounds.x,bounds.y);
	vec2 start = vec2(.5,.40)*bounds + r*vec2(cos(angle),sin(angle));
	vec2 spread = (seed-.5)*.34*min(bounds.x,bounds.y)*sin(PI*t);
	VERTEX = mix(start,dest,t+departure)-.5*bounds+spread+(seed-.5)*.12*min(bounds.x,bounds.y)*sin(PI*departure)+VERTEX*mix(2.,5.,seed.y);
	strength = (1.-smoothstep(.61,1.,t))*(.45+.45*seed.y)*(1.-smoothstep(.68,1.,departure));
	warmth = (1.-t)*seed.x;
}

void fragment() {
	vec3 pixel = textureLod(canvas,target,0.).rgb;
	if (departure>0.) {
		vec3 old = textureLod(previous,source,0.).rgb;
		pixel = bgra ? old.bgr : old;
	}
	float weight = min(1.,.16+length(pixel-paper.rgb)*2.);
	float coverage = 1.-smoothstep(.22,.5,length(UV-.5));
	COLOR = vec4(mix(pixel,copper.rgb,warmth),strength*coverage*weight);
}
