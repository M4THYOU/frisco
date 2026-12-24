extends RefCounted

const Detail = preload("res://views/precision_mesh.gd")
const Bindings = preload("res://tool_bindings.gd")
const Page = preload("res://canvas_page.gd")
const DEFAULT_CAMERA := {"yaw":30.0,"pitch":22.0,"distance":8.0,"target":[0,0,0],"fov":42.0,"spin":0.0}
const FIELDS := ["offsets","title","html","result","controls","nodes","state","camera","background","hidden","remove","show","hide","select","set","patches"]
const PARTS := ["box","sphere","cylinder","capsule","torus","plane","line","arc","mesh","loft","panel","text","group","cone","light","spot"] + Detail.PARTS
static var symbol := RegEx.create_from_string("^[a-zA-Z_][a-zA-Z_0-9]{0,63}$")
static var identifier := RegEx.create_from_string("^[a-zA-Z0-9_.,:/-]{1,160}$")

static func scalar(x) -> bool:
	return x is bool or (x is String and x.length()<=512) or finite(x)

static func finite(x, bound := 1000000.0) -> bool:
	return (x is float or x is int) and is_finite(x) and absf(x)<=bound

static func vector(v, length := 3, limit := 100000.0) -> bool:
	return v is Array and v.size()==length and v.all(func(x): return finite(x,limit))

static func named(x) -> bool:
	return x is String and identifier.search(x)!=null

static func valid_color(x) -> bool:
	return x is String and x.length()<50 and Color.from_string(x,Color(-1,-1,-1)).r>=0

static func invalid(message: String) -> Dictionary:
	return {"error":message}

static func node_error(node: Dictionary) -> String:
	for key in node:
		if key not in ["id","shape","parent","position","rotation","scale","size","color","radius","width","height","depth","bottomRadius","topRadius","lift","from","to","points","sections","axis","angles","taper","span","label","text","key","metallic","roughness","opacity","billboard","visible","unlit","texture","fontSize","pixelSize","energy","angle","range","pickable","smooth","seams","count","belt","doors","exits"]:
			return "Unknown object property "+str(key)+"."
	if not named(node.get("id")) or node.get("shape") not in PARTS: return "Check the object ID and geometry primitive."
	for attr in ["position","rotation","size","scale"]:
		if node.has(attr) and not vector(node[attr]): return "Use three numbers for "+attr+" on "+node.id+"."
	for attr in ["radius","height","width","depth","metallic","roughness","opacity","lift","fontSize","pixelSize","topRadius","bottomRadius","energy","range","angle","count","belt"]:
		if node.has(attr) and not finite(node[attr],100000): return "Invalid dimension "+attr+" on "+node.id+"."
	if node.get("range",1)<=0 or node.get("energy",0)<0 or node.get("angle",45)<1 or node.get("angle",45)>90:
		return "Check the light range, energy and angle."
	if node.has("texture") and not preload("res://views/scene_geometry.gd").materials().has(node.texture): return "Use a supplied texture name."
	if node.has("color") and not valid_color(node.color): return "Invalid color on "+node.id+"."
	for key in ["label","text","parent","key"]:
		if node.has(key) and (not node[key] is String or node[key].length()>512): return "Invalid text on "+node.id+"."
	for key in ["visible","unlit","billboard","pickable","seams","smooth"]:
		if node.has(key) and not node[key] is bool: return "Expected a boolean for "+key+"."
	if node.shape=="panel":
		if not node.get("parent") or not vector(node.get("span"),2) or not vector(node.get("angles"),2,720):
			return "A curved panel needs a loft parent, span and angles."
		if node.span[1]<=node.span[0] or node.angles[1]<=node.angles[0] or node.angles[1]-node.angles[0]>360:
			return "Panel span and angles must increase. Use at most 360 degrees."
		if node.has("taper") and (not vector(node.taper,2) or node.taper.min()<0 or node.taper[0]+node.taper[1]>node.span[1]-node.span[0]):
			return "Panel taper needs two nonnegative lengths that fit within the span."
	if node.shape in ["turbofan","wheel"]:
		if node.get("radius",0)<=0 or node.get("depth" if node.shape=="turbofan" else "width",0)<=0:
			return "Give "+node.id+" a positive radius and "+("depth." if node.shape=="turbofan" else "width.")
		if node.shape=="turbofan" and not preload("res://canvas_document.gd").valid_index(node.get("count",22),6,48):
			return "Use 6–48 fan blades."
	if node.shape in Detail.FITTED:
		if not node.get("parent") or node.get("height",1)<=0 or node.get("depth",1)<=0 or node.get("width",1)<=0:
			return "Fit "+node.id+" to a Z loft parent and use positive dimensions."
		if node.shape=="cabin":
			if not vector(node.get("span"),2) or node.span[0]>=node.span[1] or not preload("res://canvas_document.gd").valid_index(node.get("count"),1,90):
				return "A cabin needs a rising longitudinal span and a window count from 1 to 90."
			for key in ["doors","exits"]:
				var positions = node.get(key,[])
				if not positions is Array or positions.size()>12 or not positions.all(func(x):return finite(x,100000)):
					return "Give "+key+" as a short list of Z stations."
	if node.shape in ["loft","airfoil"]:
		if node.shape=="airfoil" and not preload("res://canvas_document.gd").valid_index(node.get("count",5),1,12):
			return "Use 1–12 airfoil panel divisions."
		if node.shape=="airfoil" and node.get("axis") not in ["x","y"]: return "Airfoils extend along X or Y with the leading edge toward +Z."
		if node.get("axis") not in ["x","y","z"] or not node.get("sections") is Array or node.sections.size()<2 or node.sections.size()>48:
			return "A loft needs an axis (x, y or z) and 2–48 sections."
		var index := "xyz".find(node.axis)
		var last := -INF
		for section in node.sections:
			if not vector(section,5) or section[3]<=0 or section[4]<=0 or section[index]<=last:
				return "Use [x,y,z,diameter,diameter] with positive diameters in increasing axis order on "+node.id+"."
			last = section[index]
	if node.shape in ["line","mesh","arc"]:
		var points = node.get("points",[node.get("from"),node.get("to")])
		if not points is Array or points.size()<2 or points.size()>4096: return "Invalid list of points on "+node.id+"."
		if node.shape=="mesh" and points.size()%3: return "Use triangle triples for a mesh."
		if node.shape=="arc" and points.size()!=2: return "An arc needs two coordinates."
		for point in points:
			if node.shape=="arc":
				if not vector(point,2,180) or absf(point[0])>90: return "Use latitude and longitude for "+node.id+"."
			elif not vector(point): return "Use three coordinates for each vertex."
		if node.shape=="mesh" and not node.has("points"): return "Supply triangle points for a mesh."
		node.points = points
	return ""

static func camera_error(camera: Dictionary) -> String:
	for key in camera:
		if key not in DEFAULT_CAMERA: return "Unknown camera parameter "+str(key)+"."
		if key=="target":
			if not vector(camera[key]): return "Use three coordinates for the camera target."
		elif not finite(camera[key]): return "Invalid camera parameter "+key+"."
	if camera.pitch < -90 or camera.pitch>90 or camera.distance<0.02 or camera.distance>100000 or camera.fov<5 or camera.fov>150 or absf(camera.spin)>360:
		return "Check the camera distance, angles and field of view."
	return ""

static func merge_parts(prior: Array, changes, remove: Array) -> Array:
	if not changes is Array or changes.size()>512: return [null]
	var result := prior.filter(func(part): return not remove.has(part.id))
	var seen := {}
	for patch in changes:
		if not patch is Dictionary or not named(patch.get("id")) or seen.has(patch.id): return [null]
		seen[patch.id]=true
		var index := result.find_custom(func(item): return item.id==patch.id)
		if index<0: result.append(patch.duplicate(true))
		else: result[index] = result[index].merged(patch,true)
	return result

# Use the same contract for an operation from the model and a pointer edit.
static func propose(previous: Dictionary, op: Dictionary, results: Dictionary) -> Dictionary:
	var next := previous.duplicate(true) if previous else {"offsets":{},"title":"","state":{},"controls":[],"nodes":[],"html":"","result":"","camera":DEFAULT_CAMERA.duplicate(true),"hidden":[],"select":"","background":"#f3f1eb"}
	for key in op:
		if key not in FIELDS and key not in ["op","target","as","replace"]: return invalid("Unknown interface property “"+str(key)+"”.")
	for key in ["title","result","background","select","html"]:
		if op.has(key):
			if not op[key] is String: return invalid("Invalid "+key+".")
			next[key] = op[key]
	if next.select.length()>160: return invalid("Choose a valid selection.")
	if not next.title.strip_edges() or next.title.length()>180: return invalid("Give the new tool a short title.")
	if next.result and not results.has(next.result): return invalid("That calculation is unavailable.")
	if not valid_color(next.background): return invalid("Invalid background color.")
	if op.has("replace") and not op.replace is bool: return invalid("Use true or false for replacement.")
	var remove = op.get("remove",[])
	if not remove is Array or not remove.all(named): return invalid("Specify the object IDs to remove.")
	for name in ["nodes","controls"]:
		if op.has(name) or remove:
			var base: Array = [] if op.get("replace")==true and op.has(name) else next[name]
			next[name] = merge_parts(base,op.get(name,[]),remove)
			if next[name].has(null): return invalid("Give each item a distinct ID in "+name+".")
	if op.has("patches"):
		if not op.patches is Array or op.has("html"): return invalid("Use patches or complete HTML.")
		var edits := Page.spans(next.html,op.patches)
		if not edits: return invalid("Each patch must match a unique part of the source.")
		next.html = Page.splice(next.html,edits)
	if next.nodes.size()>512 or next.controls.size()>32 or next.nodes.is_empty()==next.html.is_empty():
		return invalid("Supply one HTML template or one scene with up to 512 objects.")
	if next.html and not Page.authorable({"html":next.html,"sections":[],"title":next.title}):
		return invalid("Use static HTML, CSS and SVG without scripts or event handlers.")
	if previous and previous.nodes.is_empty()!=next.nodes.is_empty(): return invalid("Use a new tab for a different rendering engine.")
	if op.has("camera"):
		if not op.camera is Dictionary: return invalid("Check the camera settings.")
		next.camera.merge(op.camera,true)
	if op.has("offsets"):
		if not op.offsets is Dictionary: return invalid("Use an object ID and its displacement.")
		for name in op.offsets:
			if not named(name) or not vector(op.offsets[name]): return invalid("Specify a three-dimensional displacement.")
			if not next.has("offsets"): next.offsets={}
			next.offsets[name]=op.offsets[name]
		if next.offsets.size()>1200: return invalid("Too many object displacements.")
	var issue := camera_error(next.camera)
	if issue: return invalid(issue)
	for key in ["show","hide","hidden"]:
		if not op.has(key): continue
		var names = op[key] if op[key] is Array else [op[key]]
		if names.size()>1200 or not names.all(named): return invalid("Use a valid object ID.")
		if key=="hidden": next.hidden=[]
		for name in names:
			if key=="show": next.hidden.erase(name)
			elif not next.hidden.has(name): next.hidden.append(name)
	for key in ["state","set"]:
		if not op.has(key): continue
		if not op[key] is Dictionary: return invalid("Use named values for the controls.")
		for name in op[key]:
			if not symbol.search(name) or not scalar(op[key][name]): return invalid("Invalid state variable “"+name+"”.")
			next.state[name] = op[key][name]
			if key=="set" and not previous.get("state",{}).has(name) and not next.controls.any(func(c):return c.id==name):
				return invalid("Create the "+name+" control before using it.")
	if next.hidden.size()>1200: return invalid("Hide fewer components at a time.")
	if next.state.size()>128: return invalid("Too many state variables in this interface.")
	var data: Dictionary = results.get(next.result,{}).get("data",{})
	for c in next.controls:
		for key in c:
			if key not in ["id","label","value","min","max","step","bind","choices","ticks","animate"]: return invalid("Unknown control property "+str(key)+".")
		if not symbol.search(c.id) or not c.get("label",c.id) is String or c.get("label",c.id).length()>90: return invalid("Use a short control label and a simple ID.")
		var old = previous.get("controls",[]).filter(func(part):return part.id==c.id)
		if c.has("value") and (not next.state.has(c.id) or (old and old[0].get("value")!=c.value and not op.get("set",{}).has(c.id))): next.state[c.id]=c.value
		var bind = c.get("bind","")
		if bind and not next.result: return invalid("Connect "+c.id+" to a calculation first.")
		var spec: Dictionary = results.get(next.result,{}).get("spec",{})
		if bind is Dictionary:
			var column=bind.get("column")
			if not preload("res://canvas_document.gd").valid_index(column,0,16383) or bind.get("op") not in ["eq","ne","gt","gte","lt","lte","contains"]:
				return invalid("Specify a field and comparison for this filter.")
			var filters: Array=spec.filters.filter(func(f):return f.column==column and f.op==bind.op)
			if filters:
				var raw: String=filters.back().value
				next.state[c.id]=float(raw) if c.has("min") and raw.is_valid_float() else raw
			else: next.state[c.id]=c.get("value","")
		elif bind=="minimum":
			if spec.get("threshold")==null or not data.get("bounds"): return invalid("Set a numeric threshold field before adding this slider.")
			c.min=data.bounds[0]
			c.max=data.bounds[1]
			c.step=data.get("step") if data.get("step") else maxf(0.001,(c.max-c.min)/200.0)
			next.state[c.id]=spec.minimum if spec.get("minimum")!=null else c.min
		elif bind=="through":
			if not data.get("months"): return invalid("Use a date field for the timeline.")
			c.min=0
			c.max=data.months.size()-1
			c.step=1
			c.ticks=data.months
			next.state[c.id]=c.ticks.find(spec.through) if spec.get("through") in c.ticks else c.max
		elif bind=="exclude":
			if spec.get("variation")==null: return invalid("Set the variation column first.")
			next.state[c.id]=spec.exclude
		elif bind: return invalid("Use a query parameter or a local state variable.")
		if c.has("ticks") and (not c.ticks is Array or c.ticks.is_empty() or c.ticks.size()>5000 or not c.ticks.all(scalar)):
			return invalid("Provide a list of tick labels.")
		if c.has("animate") and not c.animate is bool: return invalid("Use true or false for playback.")
		var value = next.state.get(c.id)
		if not scalar(value): return invalid("Set an initial value for "+c.id+".")
		if c.has("choices"):
			if not c.choices is Array or c.choices.size()>100 or not c.choices.has(value) or not c.choices.all(scalar):
				return invalid("Check the available values for "+c.id+".")
		elif value is bool or value is String:
			if c.has("min") or c.has("max"): return invalid("Use a numeric range for "+c.id+".")
		else:
			if not finite(c.get("min")) or not finite(c.get("max")) or not finite(c.get("step",1)) or c.get("step",1)<=0 or c.min>c.max or value<c.min or value>c.max:
				return invalid("Specify a valid range and value for "+c.id+".")
	return next

static func render(tool: Dictionary, result: Dictionary) -> Dictionary:
	var bindings := Bindings.new(result.get("data",{}),tool.state,tool.hidden)
	var rendered := {"html":"","nodes":[],"title":tool.title,"aliases":{},"hidden":tool.hidden}
	if tool.html:
		var data: Dictionary=result.get("data",{})
		# A filter can empty a collection and make first.value undefined.
		# Keep the controls operable so that the user can clear that filter.
		if data.get("total")==0 and not data.get("groups") and ("{{#groups}}" in tool.html or "{{first." in tool.html or "{{#rows}}" in tool.html):
			rendered.html="<p>No matching rows.</p>"
		else:
			rendered.html=bindings.markup(tool.html)
		if not bindings.error and not Page.metadata.sub(rendered.html,"",true).strip_edges():
			rendered.html="<p>No visible items.</p>"
	else:
		rendered.nodes=bindings.geometry(tool.nodes)
		rendered.aliases=bindings.aliases
	if bindings.error: return invalid(bindings.error)
	var by_id := {}
	var vertices := 0
	var supplied := 0
	var lights := 0
	for node in rendered.nodes:
		var issue := node_error(node)
		if issue: return invalid(issue)
		if tool.get("offsets",{}).has(node.id):
			var point: Array=node.get("position",[0,0,0]).duplicate()
			for i in 3: point[i]+=tool.offsets[node.id][i]
			node.position=point
		by_id[node.id]=node
		if node.shape in ["light","spot"]: lights+=1
		if node.shape=="loft":
			if node.get("smooth",false):
				node.sections=Detail.smooth(node.sections,"xyz".find(node.axis))
			vertices+=node.sections.size()*(Detail.SIDES if node.get("smooth",false) else 32)
		if node.shape=="airfoil": vertices+=node.sections.size()*200+int(node.get("count",5))*320
		if node.shape=="turbofan": vertices+=9500
		if node.shape=="wheel": vertices+=1400
		if node.shape=="cabin": vertices+=int(node.count)*450+(node.get("doors",[]).size()+node.get("exits",[]).size())*900
		if node.shape=="windscreen": vertices+=3200
		if node.shape in ["arc","line","mesh"]: supplied+=node.get("points",[]).size()
	if lights>16: return invalid("Use at most sixteen local lights.")
	if supplied>32000: return invalid("Use fewer supplied points in this scene.")
	vertices+=supplied
	if vertices>120000: return invalid("Use fewer points in this scene.")
	for node in rendered.nodes:
		var cursor: Dictionary = node
		for depth in 24:
			if not cursor.get("parent"): break
			if not by_id.has(cursor.parent) or depth==23: return invalid("Check the parent of "+node.id+".")
			cursor=by_id[cursor.parent]
		if node.shape in Detail.FITTED:
			var parent: Dictionary=by_id[node.parent]
			if parent.shape!="loft" or parent.axis!="z": return invalid("Fit "+node.id+" to a Z loft.")
			if node.shape=="cabin":
				for z in node.span+node.get("doors",[])+node.get("exits",[]):
					if z<parent.sections[0][2] or z>parent.sections[-1][2]: return invalid("Keep "+node.id+" inside the body stations.")
			node.sections=parent.sections
			node.shell_color=parent.get("color","#988678")
		if node.shape=="panel":
			var body: Dictionary=by_id[node.parent]
			if body.shape!="loft": return invalid("A curved panel must be parented to a loft.")
			node.points=preload("res://views/scene_geometry.gd").panel_points(node,body)
			if not node.points: return invalid("Keep the panel span within the loft on "+node.id+".")
			vertices+=node.points.size()
			if vertices>120000: return invalid("Use fewer points in this scene.")
	return rendered
