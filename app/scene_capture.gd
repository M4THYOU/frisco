extends RefCounted

# Re-render one validated standalone scene in its own world. Never read the
# desktop, root viewport, page, camera, file reader, overlays or gaze target.
const Scene = preload("res://views/spatial.gd")
const MAX_PARTS := 200
# The headless evaluation driver can supply its own rasterizer. The shipping
# app always uses the real SubViewport. Scene data cannot set a Callable.
static var test_renderer: Callable

static func available() -> bool:
	return test_renderer.is_valid() or (DisplayServer.get_name()!="headless" and RenderingServer.get_rendering_device()!=null)

static func eligible(tool: Dictionary, view: Dictionary) -> bool:
	var count: int = view.get("nodes",[]).size()
	return not tool.has("scan") and not tool.get("result") and count>0 and count<=MAX_PARTS

static func digest_bytes(data: PackedByteArray) -> String:
	var hash := HashingContext.new()
	hash.start(HashingContext.HASH_SHA256)
	hash.update(data)
	return hash.finish().hex_encode()

static func fingerprint(tool: Dictionary, view: Dictionary) -> String:
	return JSON.stringify([view.nodes,tool.camera,tool.background,tool.select]).sha256_text()

static func solids(scene) -> Dictionary:
	var parts := {}
	for id in scene.objects:
		var obj = scene.objects[id]
		if not obj is MeshInstance3D or not obj.mesh or not obj.is_visible_in_tree(): continue
		var node: Dictionary = scene.descriptions[id]
		if node.shape=="plane" or obj.material_override.albedo_color.a<0.04: continue
		var box: AABB = obj.mesh.get_aabb()
		var transform: Transform3D = obj.global_transform
		var dimensions := box.size * transform.basis.get_scale().abs()
		# Exclude thin, square ground slabs from framing and grouping.
		if dimensions.y < minf(dimensions.x,dimensions.z)*0.015 and absf(transform.basis.y.normalized().y)>0.999: continue
		parts[id] = {"center":transform*box.get_center(),"half":dimensions*0.5,
			"local":obj.transform*box.get_center(),"parent":node.get("parent",""),
			"axes":[transform.basis.x.normalized(),transform.basis.y.normalized(),transform.basis.z.normalized()],
			"bounds":transform*box}
	return parts

static func bounds(parts: Dictionary) -> AABB:
	var total := AABB()
	for part in parts.values():
		total = part.bounds if not total.has_surface() else total.merge(part.bounds)
	return total

# Disjoint oriented boxes prove a gap even when the world AABBs overlap.
# Intersecting bounds do not prove the meshes touch. These are review hints,
# never an instruction to weld parts of an intentionally separated layout.
static func separated(a: Dictionary,b: Dictionary,tolerance: float) -> bool:
	if not a.bounds.grow(tolerance).intersects(b.bounds): return true
	var directions: Array = a.axes+b.axes
	for x in a.axes:
		for y in b.axes:
			var cross: Vector3 = x.cross(y)
			if cross.length_squared()>0.000001: directions.append(cross.normalized())
	for axis in directions:
		var distance := absf(axis.dot(a.center-b.center))
		for i in 3:
			distance -= absf(axis.dot(a.axes[i]))*a.half[i]+absf(axis.dot(b.axes[i]))*b.half[i]
		if distance>tolerance: return true
	return false

static func islands(parts: Dictionary,box: AABB) -> Array:
	var tolerance := maxf(0.0001,box.size.length()*0.001)
	var groups := []
	var remaining := parts.keys()
	while remaining:
		var group := [remaining.pop_back()]
		var i := 0
		while i<group.size():
			for j in range(remaining.size()-1,-1,-1):
				if not separated(parts[group[i]],parts[remaining[j]],tolerance):
					group.append(remaining.pop_at(j))
			i+=1
		groups.append(group)
	groups.sort_custom(func(a,b):return a.size()>b.size())
	return groups

static func mount(ui,tool: Dictionary,view: Dictionary,size: Vector2i):
	var scene := Scene.new()
	scene.hide()
	ui.add_child(scene)
	scene.mount(ui,"")
	scene.set_process(false)
	scene.size = size
	scene.viewport.size = size
	scene.present(tool,view)
	return scene

static func ortho(scene,box: AABB,angle: float):
	var span := maxf(0.01,box.size[box.size.max_axis_index()])
	var orbit := Basis(Vector3.RIGHT,deg_to_rad(-angle))
	scene.camera.transform = Transform3D(orbit,box.get_center()+orbit.z*span*2.0)
	scene.camera.set_orthogonal(span*1.12,0.001,span*6)
	scene.redraw()

static func pixels(scene,alpha:=false) -> Image:
	if test_renderer.is_valid(): return test_renderer.call(scene)
	scene.redraw()
	await RenderingServer.frame_post_draw
	if not is_instance_valid(scene): return null
	var image: Image = scene.viewport.get_texture().get_image()
	if image and not image.is_empty():
		if not alpha: image.convert(Image.FORMAT_RGB8)
		return image
	return null

static func study(scene,box: AABB,dimensions: Vector2i,yaw: float,pitch: float,width: float,offset:=Vector3.ZERO):
	var span := maxf(0.01,box.size[box.size.max_axis_index()])
	var orbit := Basis(Vector3.UP,deg_to_rad(yaw))*Basis(Vector3.RIGHT,deg_to_rad(-pitch))
	scene.viewport.size=dimensions
	scene.camera.keep_aspect=Camera3D.KEEP_WIDTH
	scene.camera.transform=Transform3D(orbit,box.get_center()+offset*box.size+orbit.z*span*2)
	scene.camera.set_orthogonal(span*width,0.001,span*6)
	return await pixels(scene)

static func detailed(view: Dictionary) -> bool:
	return preload("res://views/precision_mesh.gd").detailed(view)

static func capture(ui,tool: Dictionary,view: Dictionary,aspect:=1.6,extended:=false) -> Dictionary:
	if not available() or not eligible(tool,view): return {}
	var width:=1440 if extended else 832
	var size := Vector2i(width,clampi(roundi(width/aspect),width*0.46,width))
	var scene = mount(ui,tool,view,size)
	var parts := solids(scene)
	var box := bounds(parts)
	var stations:=preload("res://drawing_fit.gd").measure(scene,parts) if extended else {}
	var frames := {}
	# The first Metal draw of a new world can precede its shadow atlas.
	# Let it settle before recording the initial perspective view.
	if not test_renderer.is_valid():
		await RenderingServer.frame_post_draw
		if not is_instance_valid(scene): return {}
	frames.camera = await pixels(scene)
	if not is_instance_valid(scene): return {}
	if parts and box.size.is_finite() and box.position.is_finite():
		scene.viewport.size = Vector2i(1024,1024) if extended else Vector2i(624,624)
		ortho(scene,box,90)
		frames.top = await pixels(scene)
		if not is_instance_valid(scene): return {}
		if extended:
			var wide := box.size.y<maxf(box.size.x,box.size.z)*0.42
			var rect := Vector2i(1408,640) if wide else Vector2i(1152,1152)
			frames.front=await study(scene,box,rect,0,0,1.1)
			if not is_instance_valid(scene): return {}
			frames.side=await study(scene,box,rect,90,0,1.1)
			if not is_instance_valid(scene): return {}
			frames.detail=await study(scene,box,Vector2i(1152,768),47,4,0.32,Vector3(0,-0.14,0.39))
			if not is_instance_valid(scene): return {}
			frames.reverse=await study(scene,box,Vector2i(1200,800),-135,16,1.28)
			if not is_instance_valid(scene): return {}
			# Check the inlet, its mounting and the underside at part scale.
			for id in parts:
				if scene.descriptions[id].shape!="turbofan": continue
				var yaw := 36.0 if parts[id].center.x>box.get_center().x else -36.0
				var span: float=parts[id].bounds.size.length()
				var orbit:=Basis(Vector3.UP,deg_to_rad(yaw))*Basis(Vector3.RIGHT,deg_to_rad(-3.0))
				scene.viewport.size=Vector2i(1024,704)
				scene.camera.transform=Transform3D(orbit,parts[id].center+Vector3.UP*span*0.08+orbit.z*span*2.4)
				scene.camera.set_perspective(36,maxf(0.001,span*0.003),span*100.0)
				frames.engine=await pixels(scene)
				break
		else:
			ortho(scene,box,0)
			frames.front = await pixels(scene)
	if is_instance_valid(scene): scene.free()
	var images := []
	var names := []
	var hashes := []
	for key in frames:
		if not frames[key]: continue
		var data: PackedByteArray = frames[key].save_jpg_to_buffer(0.91)
		if not data: continue
		images.append({"inlineData":{"mimeType":"image/jpeg","data":Marshalls.raw_to_base64(data)}})
		names.append(key)
		hashes.append(digest_bytes(data))
	if not images: return {}
	return {"images":images,"views":names,"frames":hashes,"digest":fingerprint(tool,view),
		"islands":islands(parts,box),"solids":parts,"planform":stations}

# Local page artwork only. Scans remain ineligible for provider review.
static func page_image(ui,tool: Dictionary) -> String:
	if not available() or tool.get("result") or not tool.get("nodes"): return ""
	var view:=preload("res://tool_spec.gd").render(tool,{})
	if view.has("error"): return ""
	var scene=mount(ui,tool,view,Vector2i(1120,1120))
	scene.viewport.transparent_bg=true
	scene.selected=""
	scene.mark("",true)
	# Fit in camera space, preserving the chosen orientation even if the
	# interactive camera was panned or zoomed into an individual part.
	var basis: Basis=scene.camera.transform.basis
	var box:=AABB()
	for object in scene.objects.values():
		if not object is MeshInstance3D or not object.mesh or not object.is_visible_in_tree(): continue
		var transform: Transform3D=Transform3D(basis.inverse(),Vector3.ZERO)*object.global_transform
		var part: AABB=transform*object.mesh.get_aabb()
		box=box.merge(part) if box.has_surface() else part
	var span:=maxf(box.size.x,box.size.y)
	if span<=0 or not box.is_finite():
		scene.queue_free()
		return ""
	scene.camera.keep_aspect=Camera3D.KEEP_HEIGHT
	scene.camera.transform=Transform3D(basis,basis*(box.get_center()+Vector3.BACK*(box.size.z+span)))
	scene.camera.set_orthogonal(span*1.14,0.001,(box.size.z+span)*3)
	if not test_renderer.is_valid():
		scene.redraw()
		await RenderingServer.frame_post_draw
		if not is_instance_valid(scene): return ""
	var image: Image=await pixels(scene,true)
	if is_instance_valid(scene): scene.queue_free()
	if not image: return ""
	var rect:=image.get_used_rect()
	if rect.size.x<8 or rect.size.y<8 or not Rect2i(Vector2i.ONE,image.get_size()-Vector2i(2,2)).encloses(rect): return ""
	image=image.get_region(rect.grow(4).intersection(Rect2i(Vector2i.ZERO,image.get_size())))
	# Leave space for the rest of the page within the ordinary revision limit.
	while true:
		var bytes:=image.save_webp_to_buffer(true,0.9)
		if bytes.is_empty(): return ""
		if bytes.size()<=72000: return "data:image/webp;base64,"+Marshalls.raw_to_base64(bytes)
		if maxi(image.get_width(),image.get_height())<420: return ""
		image.resize(maxi(1,image.get_width()*3/4),maxi(1,image.get_height()*3/4),Image.INTERPOLATE_LANCZOS)
	return ""

# Render the actual scene from successive azimuths. Use one world-space
# pivot, one lens and one crop so the subject doesn't breathe as it turns.
static func page_turntable(ui, tool: Dictionary, current: Callable) -> Dictionary:
	if not available() or tool.get("result") or not tool.get("nodes"): return {}
	var view:=preload("res://tool_spec.gd").render(tool,{})
	if view.has("error"): return {}
	var scene=mount(ui,tool,view,Vector2i(864,864))
	scene.viewport.transparent_bg=true
	scene.selected=""
	scene.mark("",true)
	var result:=await turntable_frames(scene,current)
	if is_instance_valid(scene): scene.queue_free()
	if not result or not current.call(): return {}
	var token:=Turntable.save(ui,result)
	if not token: return {}
	return {"turn":token,"uri":result[0]}

const Turntable=preload("res://page_turntable.gd")

static func turntable_frames(scene, current: Callable) -> PackedStringArray:
	var box:=AABB()
	for node in scene.objects.values():
		if not node is MeshInstance3D or not node.mesh or not node.is_visible_in_tree(): continue
		var part: AABB=node.global_transform*node.mesh.get_aabb()
		box=box.merge(part) if box.has_surface() else part
	var span:=box.size.length()*1.04
	if span<=0 or not box.is_finite(): return []
	var initial: Basis=scene.camera.transform.basis
	scene.camera.keep_aspect=Camera3D.KEEP_HEIGHT
	scene.camera.set_orthogonal(span,.001,span*4.)
	var frames: Array[Image]=[]
	var crop:=Rect2i()
	for i in Turntable.COUNT:
		if not is_instance_valid(scene) or not current.call(): return []
		var orbit:=Basis(Vector3.UP,TAU*i/Turntable.COUNT)*initial
		scene.camera.transform=Transform3D(orbit,box.get_center()+orbit.z*span*2.)
		var image:=await pixels(scene,true)
		if not image: return []
		var rect:=image.get_used_rect()
		if not rect.has_area() or not Rect2i(Vector2i.ONE,image.get_size()-Vector2i(2,2)).encloses(rect): return []
		crop=crop.merge(rect) if i else rect
		frames.append(image)
	crop=crop.grow(4).intersection(Rect2i(Vector2i.ZERO,frames[0].get_size()))
	var angles:=PackedStringArray()
	for frame in frames:
		if not is_instance_valid(scene) or not current.call(): return []
		var image:=frame.get_region(crop)
		var data:=image.save_webp_to_buffer(true,.86)
		while data.size()>40000:
			if maxi(image.get_width(),image.get_height())<400: return []
			image.resize(maxi(1,image.get_width()*3/4),maxi(1,image.get_height()*3/4),Image.INTERPOLATE_LANCZOS)
			data=image.save_webp_to_buffer(true,.82)
		if not data: return []
		angles.append(Turntable.PREFIX+Marshalls.raw_to_base64(data))
		await scene.get_tree().process_frame
	return angles
