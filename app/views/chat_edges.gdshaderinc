// Logical coordinates keep the feather consistent across display scales.
// Only the control's own background uses this material.
instance uniform vec2 panel_size;
instance uniform float tail = 14.0;
varying vec2 local_pos;

void vertex() {
	local_pos = VERTEX;
}

float coverage(vec2 p, vec2 bounds, float right_fade) {
	vec2 remaining = bounds - p;
	return smoothstep(-12.0, 14.0, p.x)
		* smoothstep(-12.0, right_fade, remaining.x)
		* smoothstep(-12.0, 6.0, min(p.y, remaining.y));
}
