extends TextureRect

const Geometry=preload("res://views/scene_geometry.gd")
var references:=preload("res://gaze_references.gd").new()
var epoch:=0
var ui
var tab := ""
var viewport:=SubViewport.new()
var world:=Node3D.new()
var camera:=Camera3D.new()
var studio_lights: Array[DirectionalLight3D]=[]
var objects:={}
var scan_digest:=""
var scan_meshes:={}
var scan_error: Label
var descriptions:={}
var triangles:={}
var view:={}
var camera_state:={}
var detailed_view:=false
var background:=""
var review_owner:=0
var focus:=""
var selected:=""
var dragging:=false
var panning:=false
var moved:=false
var last_sample:=-1
var spin:=0.0
var base_colors:={}
var hover:=""
var tool_tip: Label
var gesture:=""
var translating:=""
var drag_start:=Vector2.ZERO
var drag_last:=Vector2.ZERO
var anchor:=Vector3.ZERO
var original_position:=Vector3.ZERO
var drag_depth:=0.0

func shift_at(point: Vector2) -> Vector3:
	return camera.project_position(point*Vector2(viewport.size)/size,drag_depth)

func mount(workspace,id: String):
	ui=workspace
	tab=id
	expand_mode=EXPAND_IGNORE_SIZE
	mouse_filter=MOUSE_FILTER_STOP
	mouse_force_pass_scroll_events=false
	clip_contents=true
	viewport.own_world_3d=true
	viewport.msaa_3d=Viewport.MSAA_4X
	viewport.render_target_update_mode=SubViewport.UPDATE_ONCE
	add_child(viewport)
	viewport.add_child(world)
	viewport.add_child(camera)
	camera.current=true
	var environment := Environment.new()
	environment.background_mode=Environment.BG_COLOR
	environment.ambient_light_source=Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color=Color(0.93,0.95,1)
	environment.ambient_light_energy=0.58
	camera.environment=environment
	for spec in [[Vector3(-48,-36,0),1.05,Color(1,0.96,0.89)],[Vector3(-24,134,0),0.37,Color(0.86,0.92,1)]]:
		var sun:=DirectionalLight3D.new()
		sun.rotation_degrees=spec[0]
		sun.light_energy=spec[1]
		sun.light_color=spec[2]
		sun.shadow_enabled=spec[1]>1.0
		sun.shadow_bias=0.055
		sun.shadow_blur=1.7
		studio_lights.append(sun)
		viewport.add_child(sun)
	texture=viewport.get_texture()
	tool_tip=ui.label_at(self,"",12,ui.INK,520)
	tool_tip.add_theme_stylebox_override("normal",ui.surface(ui.BG,7,ui.LINE))
	tool_tip.horizontal_alignment=HORIZONTAL_ALIGNMENT_CENTER
	tool_tip.hide()
	resized.connect(arrange)
	mouse_exited.connect(func():tool_tip.hide())
	visibility_changed.connect(func():
		if not visible:
			dragging=false
			clear_mark()
		else: arrange())
	arrange()

func arrange():
	if not is_inside_tree(): return
	var scale_factor:=minf(get_window().content_scale_factor,2.0)
	viewport.size=Vector2i((size*scale_factor).max(Vector2(2,2)).min(Vector2(4096,4096)))
	pose()
	redraw()

func redraw():
	viewport.render_target_update_mode=SubViewport.UPDATE_ONCE

func lighting(precision: bool):
	# Keep white paint, metal and glass distinct in the close-up views.
	# Other tools (including diagrams with unlit colours) keep their palette.
	var env:=camera.environment
	env.tonemap_mode=Environment.TONE_MAPPER_ACES if precision else Environment.TONE_MAPPER_LINEAR
	env.tonemap_white=4.2 if precision else 1.0
	env.tonemap_exposure=0.94 if precision else 1.0
	env.ambient_light_energy=0.29 if precision else 0.58
	studio_lights[0].rotation_degrees=Vector3(-54,-42,0) if precision else Vector3(-48,-36,0)
	studio_lights[0].light_energy=1.2 if precision else 1.05
	studio_lights[0].shadow_blur=3.2 if precision else 1.7
	studio_lights[1].light_energy=0.48 if precision else 0.37

func preview_review(owner: int,tool: Dictionary,content: Dictionary):
	if dragging or (review_owner and review_owner!=owner): return
	clear_mark()
	present(tool,content)
	review_owner=owner
	tool_tip.hide()

func present(tool: Dictionary, content: Dictionary):
	# A real installation, including a concurrent local edit, always
	# supersedes a provisional render without changing the undo baseline.
	if review_owner:
		dragging=false
		translating=""
		review_owner=0
	var next:={}
	for item in content.nodes: next[item.id]=item
	var old_detail:=detailed_view
	var digest: String=tool.get("scan",{}).get("digest","")
	if digest!=scan_digest:
		scan_digest=digest
		scan_meshes={}
		if scan_error: scan_error.hide()
		for child in objects.values(): child.queue_free()
		objects.clear()
		descriptions.clear()
		triangles.clear()
		base_colors.clear()
		if digest:
			var asset:=preload("res://scan_asset.gd").open(ui,digest)
			if not asset:
				scan_digest=""
				camera_state={}
				if not scan_error:
					scan_error=ui.label_at(self,"The saved 3D model is missing or damaged.",16,ui.INK)
					scan_error.horizontal_alignment=HORIZONTAL_ALIGNMENT_CENTER
					scan_error.vertical_alignment=VERTICAL_ALIGNMENT_CENTER
					scan_error.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
				scan_error.show()
				redraw()
				return
			scan_meshes=asset.meshes
	if descriptions!=next:
		detailed_view=not scan_meshes.is_empty() or Geometry.Detail.detailed(content)
		lighting(detailed_view)
		# A static scene also needs a draw after the first shadow update.
		if not RenderingServer.frame_post_draw.is_connected(redraw):
			RenderingServer.frame_post_draw.connect(redraw,CONNECT_ONE_SHOT)
		epoch+=1
		references.reset()
		# Detach children before replacing their parents. Unchanged meshes,
		# material instances and picking acceleration structures stay alive.
		for id in objects:
			var object: Node3D=objects[id]
			if object.get_parent()!=world: object.reparent(world,false)
		for id in objects.keys():
			if descriptions.get(id)==next.get(id): continue
			var object: Node3D=objects[id]
			world.remove_child(object)
			object.queue_free()
			objects.erase(id)
			triangles.erase(id)
			base_colors.erase(id)
		for id in next:
			if objects.has(id): continue
			var desc: Dictionary=next[id]
			var object: Node3D
			if scan_meshes.has(id) and desc.shape=="group":
				object=MeshInstance3D.new()
				object.mesh=scan_meshes[id]
			else:
				object=Geometry.object(desc)
			object.position=Geometry.vec(desc.get("position",[0,0,0]))
			object.rotation_degrees=Geometry.vec(desc.get("rotation",[0,0,0]))
			object.scale=Geometry.vec(desc.get("scale",[1,1,1]))
			object.visible=desc.get("visible",true)
			objects[id]=object
			if object is MeshInstance3D and object.material_override: base_colors[id]=object.material_override.albedo_color
			world.add_child(object)
		for id in next:
			if next[id].get("parent"): objects[id].reparent(objects[next[id].parent],false)
		descriptions=next
		focus=""
		tool_tip.hide()
	view=content
	selected=tool.select
	background=tool.background
	camera.environment.background_color=Color.from_string(background,Color.WHITE)
	if not camera_state or camera_state!=tool.camera or detailed_view!=old_detail:
		camera_state=tool.camera.duplicate()
		spin=ui.studio.rotations.get(tab,0.0) if camera_state.spin else 0.0
		pose()
	mark(hover,true)
	redraw()

func pose():
	if not camera_state: return
	var center:=Geometry.vec(camera_state.target)
	var yaw:=deg_to_rad(camera_state.yaw+spin)
	var pitch:=deg_to_rad(camera_state.pitch)
	var orbit:=Basis(Vector3.UP,yaw)*Basis(Vector3.RIGHT,-pitch)
	camera.transform=Transform3D(orbit,center+orbit.z*camera_state.distance)
	# Detailed models are composed and reviewed at 16:10. Keep that entire
	# composition on narrow or split Canvases without changing saved zoom.
	var aspect:=1.6 if detailed_view else 1.0
	if size.x<size.y*aspect:
		camera.keep_aspect=Camera3D.KEEP_WIDTH
		camera.fov=rad_to_deg(2*atan(aspect*tan(deg_to_rad(camera_state.fov)*0.5)))
	else:
		camera.keep_aspect=Camera3D.KEEP_HEIGHT
		camera.fov=camera_state.fov
	camera.near=clampf(camera_state.distance/500.0,0.001,1)
	camera.far=maxf(100,camera_state.distance*100)
	redraw()

func pick(point: Vector2) -> String:
	if size.x<2 or size.y<2: return ""
	var p:=point*Vector2(viewport.size)/size
	var eye:=camera.project_ray_origin(p)
	var ray:=camera.project_ray_normal(p)
	var closest:=INF
	var chosen:=""
	for id in objects:
		var object: Node3D=objects[id]
		if not object.is_visible_in_tree() or not object is GeometryInstance3D or descriptions[id].get("pickable",true)==false: continue
		if base_colors.has(id) and base_colors[id].a<0.15: continue
		var transform3:=object.global_transform
		if is_zero_approx(transform3.basis.determinant()): continue
		var inv:=transform3.affine_inverse()
		var origin:=inv*eye
		var direction:=(inv.basis*ray).normalized()
		var box: AABB=object.get_aabb()
		var position=box.grow(0.0001).intersects_ray(origin,direction)
		if position==null: continue
		if object is MeshInstance3D:
			if not object.mesh or object.mesh.get_surface_count()==0: continue
			if not triangles.has(id): triangles[id]=object.mesh.generate_triangle_mesh()
			if not triangles[id]: continue
			var found: Dictionary=triangles[id].intersect_ray(origin,direction)
			if not found: continue
			position=found.position
		var distance:=eye.distance_to(transform3*Vector3(position))
		if distance<closest:
			closest=distance
			chosen=id
	return chosen

func mark(key: String,force:=false):
	if not force and focus==key: return
	focus=key
	for id in objects:
		var object=objects[id]
		if not object is MeshInstance3D: continue
		var on: bool = id==key or view.aliases.get(id,"-")==key or (selected and (id==selected or view.aliases.get(id)==selected))
		# Preserve explicit selection and gaze references, but don't flash
		# an entire unlabelled backdrop when looking between components.
		if on and id==key and selected!=key and descriptions[id].shape=="plane" and not descriptions[id].get("label"):
			var extent: Vector3=object.get_aabb().size*object.global_transform.basis.get_scale().abs()
			if minf(extent.x,extent.z)>camera_state.distance: on=false
		if not object.material_override:
			for i in object.mesh.get_surface_count():
				var finish: StandardMaterial3D=object.mesh.surface_get_material(i)
				finish.emission_enabled=on
				if on:
					finish.emission=Color(0.85,0.45,0.18)
					finish.emission_energy_multiplier=.36
			continue
		var mat: StandardMaterial3D=object.material_override
		mat.emission_enabled=on
		if on:
			mat.emission=Color(0.85,0.45,0.18)
			mat.emission_energy_multiplier=0.48
			if mat.shading_mode==BaseMaterial3D.SHADING_MODE_UNSHADED: mat.albedo_color=Color(Color("#ea904d"),base_colors[id].a)
		elif mat.shading_mode==BaseMaterial3D.SHADING_MODE_UNSHADED:
			mat.albedo_color=base_colors[id]
	redraw()

func clear_mark():
	if hover:
		hover=""
		mark("")
		if ui: ui.studio.highlight(tab,"")

func _process(dt: float):
	if not visible or not camera_state or review_owner: return
	if camera_state.spin and not dragging and not ui.voice:
		spin=fmod(spin+dt*camera_state.spin,360.0)
		ui.studio.rotations[tab]=spin
		pose()
	var g=ui.gaze_view
	if not g or g.stage!="tracking" or not g.has_live_dot() or ui.camera_covers_canvas() or ui.shade or ui.dock.blocks_gaze(g) or not get_global_rect().has_point(g.dot_position()):
		clear_mark()
		return
	if last_sample==g.last_eyes: return
	last_sample=g.last_eyes
	var id:=pick(g.dot_position()-global_position)
	if not id:
		clear_mark()
		return
	var label: String=descriptions[id].get("label",id)
	var key: String=view.aliases.get(id,id)
	references.observe({"id":id,"key":key,"label":label,"tag":"object"},last_sample,g.get("mouse_mode")==true)
	if hover!=key:
		hover=key
		mark(key)
		ui.studio.highlight(tab,key)

func _gui_input(event):
	if not camera_state or ui.shade: return
	if event is InputEventMouseButton and event.button_index in [1,2,3]:
		dragging=event.pressed
		if dragging:
			moved=false
			drag_start=event.position
			drag_last=event.position
			translating=pick(event.position) if not review_owner and event.alt_pressed and event.button_index==1 else ""
			if translating:
				var part: Node3D=objects[translating]
				original_position=part.position
				drag_depth=maxf(camera.near,-camera.to_local(part.global_position).z)
				anchor=shift_at(event.position)
			panning=event.button_index!=1 or event.shift_pressed
			gesture=str(Time.get_ticks_usec())
		elif review_owner:
			# Orbit and zoom are local to the preview. An unpublished part
			# cannot be picked, translated or saved into the old model.
			moved=false
		elif moved and translating:
			if objects.has(translating):
				var part: Node3D=objects[translating]
				var delta: Vector3=part.position-original_position
				part.position=original_position
				var shift: Vector3=Geometry.vec(ui.tabs.tools[tab].get("offsets",{}).get(translating,[0,0,0]))+delta
				ui.studio.direct(tab,{"offsets":{translating:[shift.x,shift.y,shift.z]}},gesture)
			translating=""
		elif moved:
			camera_state.yaw+=spin
			spin=0
			camera_state.spin=0.0
			ui.studio.direct(tab,{"camera":camera_state.duplicate()},gesture)
		else:
			var id:=pick(event.position)
			ui.studio.pick(tab,view.aliases.get(id,id))
		accept_event()
	elif event is InputEventMouseMotion:
		if dragging:
			if not moved and drag_start.distance_to(event.position)<2: return
			moved=true
			tool_tip.hide()
			if translating:
				if objects.has(translating):
					var part: Node3D=objects[translating]
					var parent: Node3D=part.get_parent()
					if not is_zero_approx(parent.global_basis.determinant()):
						part.position=original_position+parent.global_basis.inverse()*(shift_at(event.position)-anchor)
						redraw()
				return
			# Window-targeted events can carry a zero device delta.
			var delta: Vector2=event.position-drag_last
			drag_last=event.position
			if panning:
				var k: float=camera_state.distance/maxf(size.y,1)
				var point: Vector3=Geometry.vec(camera_state.target)+(-camera.basis.x*delta.x+camera.basis.y*delta.y)*k
				camera_state.target=[point.x,point.y,point.z]
			else:
				camera_state.yaw-=delta.x*0.38
				camera_state.pitch=clampf(camera_state.pitch+delta.y*0.38,-90,90)
			pose()
		else:
			var id:=pick(event.position)
			tool_tip.visible=not id.is_empty()
			if id:
				tool_tip.text=descriptions[id].get("label",id)
				var w:=minf(240,ui.face(12).get_string_size(tool_tip.text,HORIZONTAL_ALIGNMENT_LEFT,-1,12).x+28)
				ui.place(tool_tip,clampf(event.position.x+14,0,maxf(0,size.x-w)),maxf(0,event.position.y-36),w,28)
	elif event is InputEventMagnifyGesture or event is InputEventPanGesture or (event is InputEventMouseButton and event.pressed and event.button_index in [4,5]):
		var factor: float
		if event is InputEventMagnifyGesture: factor=1.0/maxf(event.factor,0.01)
		elif event is InputEventPanGesture: factor=exp(event.delta.y*0.14)
		else: factor=0.87 if event.button_index==4 else 1.15
		var distance:=clampf(camera_state.distance*factor,0.02,100000)
		if review_owner:
			camera_state.distance=distance
			pose()
		else:
			ui.studio.direct(tab,{"camera":{"distance":distance}},"zoom-"+str(Time.get_ticks_msec()/600))
		accept_event()
