shader_type canvas_item;
render_mode unshaded;

uniform float seconds;
uniform float amount;
uniform float activity;
uniform float level;
uniform float extent;
uniform vec4 ink : source_color;
uniform vec4 copper : source_color;
uniform vec4 voice : source_color;
varying vec4 tint;

vec2 rotate_pair(vec2 p, float a) {
	return p*cos(a)+vec2(-p.y,p.x)*sin(a);
}

vec3 motor(vec3 p, int part, float t) {
	if (part==0) {
		p.xz=rotate_pair(p.xz,-.60*sin(t*.87)-.21);
	} else if (part==1) {
		p.xz=rotate_pair(p.xz,-.84-.82*sin(.91*t));
		p.yz=rotate_pair(p.yz,.54*cos(.9*t));
	} else if (part==2) {
		p.xy=rotate_pair(p.xy,-.55*t);
		p.yz=rotate_pair(p.yz,.87+.52*sin(.8*t));
	} else {
		p.xz=rotate_pair(p.xz,-1.8*t);
	}
	p.xz=rotate_pair(p.xz,-.24*sin(t*.9));
	p.yz=rotate_pair(p.yz,.24+.18*cos(t*.78));
	p.xy=rotate_pair(p.xy,-.34+.10*sin(t*.7));
	return p;
}

void vertex() {
	float id=float(INSTANCE_ID);
	vec2 seed=fract(vec2(id*.75487766,id*.56984029));
	float metal=mod(INSTANCE_CUSTOM.w,2.);
	vec3 point=motor(INSTANCE_CUSTOM.xyz,int(INSTANCE_CUSTOM.w*.5),seconds);
	vec2 projected=point.xy/(780.*(1.-point.z/1800.));
	float delay=.17*seed.x+.38*min(1.,length(projected)*3.8);
	float morph=smoothstep(delay,delay+.45,amount);
	float angle=id*2.39996323+seconds*.27;
	float ring=.147+.021*sin(angle*3.+seconds)+.013*cos(angle*5.-1.35*seconds)
		+level*.036*sin(angle*6.+seconds*3.);
	float r=sqrt(seed.y)*.305;
	if (INSTANCE_ID%5==0) r=ring+(r-.204)*.26;
	float pulse=exp(-abs(r-ring)*61.);
	// A quiet conversation keeps a smaller, slower version of the same field.
	float calm=(1.-activity)*smoothstep(.55,1.,amount);
	r*=mix(1.,.62+.033*sin(seconds*1.45),calm);
	vec2 field=r*vec2(cos(angle),sin(angle));
	vec2 p=mix(rotate_pair(projected,2.6*morph),field,morph)
		+.13*sin(PI*morph)*(seed-.5);
	float radius=mix(.94,.55+.7*pulse+level*.45,morph);
	VERTEX=extent*p+VERTEX*max(1.35,extent*radius/236.);
	vec3 tone=mix(ink.rgb,mix(copper.rgb,voice.rgb,level),smoothstep(.28,.86,pulse));
	float coverage=(.065+.52*pulse+.19*exp(-r*r*65.))*(1.-.59*calm);
	float depth=clamp(.56+point.z*.0025+(.5-seed.x)*.28+metal*.1,.14,1.);
	tint=vec4(mix(mix(ink.rgb,copper.rgb,metal),tone,morph),mix(depth,coverage,morph));
}

void fragment() {
	COLOR=vec4(tint.rgb,tint.a*(1.-smoothstep(.29,.5,length(UV-.5))));
}
