shader_type canvas_item;

// In the live feed, ease clipped text into the top edge of the transcript.
uniform float top = 0.0;
uniform float depth = 0.0;
void fragment() {
	if (depth > 0.0) {
		COLOR.a *= smoothstep(top, top + depth, SCREEN_UV.y);
	}
}
