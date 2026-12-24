extends RefCounted

# Only locally produced, self-contained GLBs. The model provider can edit the
# usual scene groups, but cannot supply an asset ID, bytes or filesystem path.
const Spec = preload("res://tool_spec.gd")


static func path_for(ui,digest: String) -> String:
	if digest.length()!=64 or not digest.is_valid_hex_number(false): return ""
	var folder: String=ui.project.directory if ui.project.enabled else "user://"
	return folder.path_join("models").path_join(digest+".glb")

# A mesh can be identical across two different photo selections. Keep the
# evidence immutable and let the tool's own version history reference it.
static func views_path(ui, digest: String) -> String:
	var path:=path_for(ui,digest)
	return path.get_basename()+".views" if path else ""

static func save_views(ui, source: String) -> String:
	var digest:=FileAccess.get_sha256(source)
	var dest:=views_path(ui,digest)
	if not dest: return ""
	var dir:=DirAccess.open(source.get_base_dir())
	if not dir or dir.copy(source,ProjectSettings.globalize_path(dest+".tmp"),FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER)!=OK: return ""
	if DirAccess.rename_absolute(dest+".tmp",dest)!=OK: return ""
	return digest

static func target(ui,id: String) -> Dictionary:
	return {"id":id,"revision":ui.tabs.revision(id)}

static func current(ui, binding: Dictionary) -> bool:
	return binding.has("id") and binding.id in ui.tabs.opened and ui.tabs.tools.get(binding.id,{}).has("scan") and binding.revision==ui.tabs.revision(binding.id)

static func decode(bytes: PackedByteArray) -> Dictionary:
	if bytes.size()<28 or bytes.size()>24000000 or bytes.decode_u32(0)!=0x46546c67 or bytes.decode_u32(4)!=2: return {}
	var length:=bytes.decode_u32(12)
	if bytes.decode_u32(16)!=0x4e4f534a or bytes.decode_u32(8)!=bytes.size() or length<2 or length>1048576 or length+20>=bytes.size(): return {}
	var data:=preload("res://canvas_document.gd").parse(bytes.slice(20,20+length).get_string_from_utf8())
	if not data or data.get("extensionsUsed") or data.get("animations") or data.get("skins"): return {}
	if not data.get("buffers") is Array or not data.get("images",[]) is Array: return {}
	for buffer in data.get("buffers",[])+data.get("images",[]):
		if not buffer is Dictionary or buffer.has("uri"): return {}
	var doc:=GLTFDocument.new()
	var state:=GLTFState.new()
	if doc.append_from_buffer(bytes,"",state)!=OK: return {}
	var root:=doc.generate_scene(state)
	if not root: return {}
	var groups:={}
	var bounds:=AABB()
	var first:=true
	for part in root.find_children("*","MeshInstance3D",true,false):
		var label:=String(part.get_parent().name) if part.get_parent()!=root else "Body"
		if not groups.has(label): groups[label]=ArrayMesh.new()
		var mesh: ArrayMesh=groups[label]
		# The local exporter bakes the component transforms in model space.
		for i in part.mesh.get_surface_count():
			var arrays: Array=part.mesh.surface_get_arrays(i)
			mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,arrays)
			var material: StandardMaterial3D=part.mesh.surface_get_material(i)
			if not material: material=StandardMaterial3D.new()
			else: material=material.duplicate()
			if arrays[Mesh.ARRAY_COLOR]:
				material.vertex_color_use_as_albedo=true
				material.vertex_color_is_srgb=true
				material.metallic=0
				material.roughness=.68
			mesh.surface_set_material(mesh.get_surface_count()-1,material)
		bounds=part.mesh.get_aabb() if first else bounds.merge(part.mesh.get_aabb())
		first=false
	root.free()
	if not groups or groups.size()>128 or not bounds.is_finite() or not bounds.has_volume(): return {}
	var nodes:=[]
	var meshes:={}
	for label in groups:
		var id:="part_"+str(nodes.size()+1)
		nodes.append({"id":id,"shape":"group","label":label})
		meshes[id]=groups[label]
	return {"nodes":nodes,"meshes":meshes,"bounds":bounds}

static func open(ui, digest: String) -> Dictionary:
	var path:=path_for(ui,digest)
	if not path or not FileAccess.file_exists(path): return {}
	var file:=FileAccess.open(path,FileAccess.READ)
	if not file or file.get_length()>24000000: return {}
	var bytes:=file.get_buffer(file.get_length())
	if preload("res://scene_capture.gd").digest_bytes(bytes)!=digest: return {}
	return decode(bytes)

static func camera_for(asset: Dictionary, result: Dictionary) -> Dictionary:
	var center: Vector3=asset.bounds.get_center()
	var orbit:=Basis(Vector3.UP,deg_to_rad(result.yaw))*Basis(Vector3.RIGHT,-deg_to_rad(result.pitch))
	var fov:=34.0
	var reach:=0.0
	# Fit the actual vertices, not the empty corners of a diagonal cross.
	for mesh in asset.meshes.values():
		for i in mesh.get_surface_count():
			var vertices: PackedVector3Array=mesh.surface_get_arrays(i)[Mesh.ARRAY_VERTEX]
			var local:=Transform3D(orbit,center).affine_inverse()*vertices
			for p in local:
				reach=maxf(reach,p.z+maxf(absf(p.x)/1.6,absf(p.y))/tan(deg_to_rad(fov*.5)))
	return {"yaw":result.yaw,"pitch":result.pitch,"distance":reach*1.28,"fov":fov,
		"target":[center.x,center.y,center.z],"spin":0.0}

static func description(result: Dictionary) -> String:
	if result.get("astra"):
		return "I made a 3D model from %d views. Hidden details are estimates." % result.indices.size()
	if result.get("partial"):
		return "I made a first model from the clearest view. It may show only part of the object."
	return "I made a 3D model from the clearest view. Hidden surfaces are estimates."

static func can_rescan(ui, run) -> bool:
	# A provider cannot choose a destination or replace another tab. Also
	# check at publication so edits made during inference are preserved.
	if run.scan_target: return current(ui,run.scan_target)
	var id: String=run.turn.origin
	return id==run.turn.active_at_send and id in ui.tabs.opened and ui.tabs.tools.get(id,{}).has("scan") and run.turn.revisions.get(id)==ui.tabs.revision(id)

static func publish(ui,run,result: Dictionary,source: String) -> String:
	if result.get("kind")!="object" or not Spec.finite(result.get("yaw"),360) or not Spec.finite(result.get("pitch"),90):
		return "The 3D engine returned an invalid model description."
	if run.rescan and not can_rescan(ui,run):
		return "The model changed during the scan. I kept your edits."
	var bytes:=FileAccess.get_file_as_bytes(source)
	var asset:=decode(bytes)
	if not asset: return "I couldn’t open the generated 3D model."
	var digest:=FileAccess.get_sha256(source)
	var dest:=path_for(ui,digest)
	if DirAccess.make_dir_recursive_absolute(dest.get_base_dir())!=OK: return "I couldn’t create the local model folder."
	var file:=FileAccess.open(dest+".tmp",FileAccess.WRITE)
	if not file or not file.store_buffer(bytes): return "I couldn’t save the 3D model. Check the available space."
	file.close()
	if DirAccess.rename_absolute(dest+".tmp",dest)!=OK: return "I couldn’t save the 3D model in this project."
	var camera:=camera_for(asset,result)
	var title: String="3D model"
	if run.scan_target:
		title=ui.tabs.title(run.scan_target.id)
	elif result.get("astra") and result.get("title") is String and result.title.length()<=60 and result.title.strip_edges():
		title=result.title.strip_edges()
	var tool:=Spec.propose({},{"title":title,"nodes":asset.nodes,"camera":camera,"background":"#edece9"},{})
	if tool.has("error"): return tool.error
	var view:=Spec.render(tool,{})
	if view.has("error"): return view.error
	tool.scan={"digest":digest,"home":camera,"kind":result.kind,"partial":result.get("partial",false)}
	if result.get("astra"):
		var views:=save_views(ui,source.get_base_dir().path_join("views.json"))
		if not views: return "I couldn’t save the selected photos. Check the free space on this Mac."
		tool.scan.views=views
		# Keep the selector's observation with this exact revision, separate from
		# mesh group names and from the private, local-only photo archive.
		var observation=result.get("observation")
		if observation is String and observation.length()<=512 and observation.strip_edges():
			tool.scan.observation=observation.strip_edges()
	var id: String=run.scan_target.id if run.scan_target else (run.turn.origin if run.rescan else ui.studio.fresh("tool"))
	var plan:=preload("res://tool_plan.gd").new(ui,run)
	if not run.rescan: plan.created.append(id)
	plan.affected.append(id)
	plan.next_tools[id]=tool
	plan.rendered[id]=view
	run.answer.tab_ids=[]
	run.question.tab_ids=[id if run.scan_target else run.turn.origin]
	if ui.camera_feeds and ui.camera_revision==run.turn.camera_revision and (not run.rescan or ui.studio.navigation==plan.navigation):
		ui.set_camera_feeds(false)
	ui.studio.publish(plan)
	run.scan_result=target(ui,id)
	var message:=description(result)
	if run.rescan:
		if run.scan_target: message="I updated the model using %d views." % result.indices.size()
		if run.answer.get("tool_change"):
			message+=" Undo restores the previous model."
		else:
			message="The new view gave the same model."
	if ui.tabs.active!=id: message+=" Open “"+title+"” to see it."
	run.answer.body=message
	run.client.parts=[{"text":message}]
	return ""

static func export_original(ui, tool: Dictionary):
	ui.close_dialog()
	var path:=path_for(ui,tool.scan.digest)
	if not path or FileAccess.get_sha256(path)!=tool.scan.digest:
		ui.note(ui.dialog("Export failed"),"The saved model is missing or damaged.")
		return
	DisplayServer.file_dialog_show("Export original model","",tool.title.validate_filename()+".glb",
		false,DisplayServer.FILE_DIALOG_MODE_SAVE_FILE,["*.glb"],func(ok,paths,_filter):
			if not ok: return
			if not path or DirAccess.copy_absolute(path,paths[0])!=OK:
				ui.note(ui.dialog("Export failed"),"Choose a writable location and try again."))
