shader_type canvas_item;
#include "res://views/chat_edges.gdshaderinc"

void fragment() {
	COLOR.a *= coverage(local_pos, panel_size, tail);
}
