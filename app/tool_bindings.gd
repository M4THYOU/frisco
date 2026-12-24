extends RefCounted

# Data bindings use a small arithmetic language. No Expression, method calls,
# identifiers from the scene tree, resource references or executable source.
const MAX_OUTPUT := 780000
static var field := RegEx.create_from_string(r"\{\{\s*([^{}]+?)\s*\}\}")
static var token := RegEx.create_from_string(r"""\G\s*(?:([0-9]+(?:\.[0-9]+)?|\.[0-9]+)|([A-Za-z_][A-Za-z_0-9.]*)|('([^']*)')|(<=|>=|==|!=|[-+*/%(),<>]))""")
const PRECEDENCE := {"==":1,"!=":1,"<":1,">":1,"<=":1,">=":1,"+":2,"-":2,"*":3,"/":3,"%":3}
var error := ""
var budget := 160000
var env := {}
var tokens := []
var pos := 0
var cache := {}
var hidden := {}
var source := {}
var aliases := {}

func _init(data := {}, state := {}, exclude := []):
	source = data
	for key in exclude: hidden[key] = true
	env = {"state":state, "total":data.get("total",0), "groupCount":data.get("groupCount",0),
		"count":data.get("groups",[]).size(),"pi":PI, "true":true,"false":false}
	for key in state:
		if not env.has(key): env[key] = state[key]
	var groups: Array = data.get("groups",[])
	env.max = 0.0
	env.min = 0.0
	for group in groups:
		if group.get("value")!=null:
			env.max = maxf(env.max,group.value)
			env.min = minf(env.min,group.value)
	if groups: env.first = groups.front()

func fail(message: String):
	if not error: error = message
	return 0

func read(name: String):
	var value = env
	for part in name.replace("[",".").replace("]","").split("."):
		if value is Dictionary and value.has(part): value = value[part]
		elif value is Array and part.is_valid_int() and int(part)>=0 and int(part)<value.size(): value = value[int(part)]
		else: return fail("Unknown data field “"+name+"”.")
	return value

func lex(text: String) -> Array:
	if text.length()>250: fail("Use a shorter formula."); return []
	var out := []
	var index := 0
	while index<text.length():
		var m := token.search(text,index)
		if not m or out.size()>=72: fail("Invalid formula “"+text+"”."); return []
		out.append(m.get_string().strip_edges())
		index = m.get_end()
	return out

func numeric(value) -> float:
	if value is int or value is float or (value is String and value.is_valid_float()):
		if is_finite(float(value)) and absf(float(value))<=1e18: return float(value)
	fail("This formula needs a finite number.")
	return 0.0

func peek() -> String:
	return tokens[pos] if pos<tokens.size() else ""

func formula(level := 0):
	var name := peek()
	pos += 1
	if not name or error: return fail("Incomplete formula.")
	var left
	if name.is_valid_float(): left = numeric(name)
	elif name.begins_with("'"): left = name.substr(1,name.length()-2)
	elif name=="-": left = -numeric(formula(4))
	elif name=="(":
		left = formula()
		if peek()!=")": return fail("Missing right parenthesis.")
		pos += 1
	elif peek()=="(":
		pos += 1
		var args := [formula()]
		while peek()=="," and not error:
			pos += 1
			args.append(formula())
		if peek()!=")": return fail("Incomplete function.")
		pos += 1
		if name=="if" and args.size()==3: left = args[1] if args[0] else args[2]
		elif args.size()==1:
			var a := numeric(args[0])
			match name:
				"sin": left=sin(a)
				"cos": left=cos(a)
				"round": left=roundf(a)
				"floor": left=floorf(a)
				"ceil": left=ceilf(a)
				"abs": left=absf(a)
				"sqrt": left=sqrt(maxf(a,0))
				_: return fail("Unknown function "+name+".")
		elif args.size()==2 and name in ["min","max"]:
			var a := numeric(args[0])
			var b := numeric(args[1])
			left = minf(a,b) if name=="min" else maxf(a,b)
		else: return fail("Check the arguments to "+name+".")
	else: left=read(name)
	while not error and PRECEDENCE.get(peek(),-1)>=level:
		var op := peek()
		pos += 1
		var right = formula(PRECEDENCE[op]+1)
		if op in ["==","!="]:
			left = (str(left)==str(right)) == (op=="==")
			continue
		var x := numeric(left)
		var y := numeric(right)
		match op:
			"+": left=x+y
			"-": left=x-y
			"*": left=x*y
			"/": left=x/y if y!=0 else 0.0
			"%": left=fmod(x,y) if y!=0 else 0.0
			"<": left=x<y
			">": left=x>y
			"<=": left=x<=y
			">=": left=x>=y
	return left

func evaluate(text: String):
	if not cache.has(text): cache[text] = lex(text)
	tokens = cache[text]
	pos = 0
	budget -= tokens.size()+1
	if budget<0: return fail("This display uses too many calculations.")
	var value = formula()
	if pos!=tokens.size(): return fail("Unexpected expression in "+text+".")
	if value is Array or value is Dictionary: return fail("Select one value of "+text+".")
	if value is float: return numeric(value)
	return value

func string_value(value) -> String:
	if value==null: return "—"
	if value is float: return String.num(value,6).trim_suffix(".0")
	return str(value)

func expand(text: String, html := false):
	if not "{{" in text: return text
	var output := ""
	var offset := 0
	for m in field.search_all(text):
		var value = evaluate(m.get_string(1))
		if error: return ""
		if not html and m.get_string()==text: return value
		var formatted := string_value(value)
		output += text.substr(offset,m.get_start()-offset)+(formatted.xml_escape(true) if html else formatted)
		if output.length()>MAX_OUTPUT: return fail("Too much output.")
		offset = m.get_end()
	return output+text.substr(offset)

func items(name: String) -> Array:
	if name in ["groups","rows","points"]:
		return source.get(name,[])
	if name.is_valid_int() and int(name)>0 and int(name)<=512:
		var result := []
		for i in int(name): result.append({"id":"item-"+str(i)})
		return result
	fail("Unknown collection “"+name+"”.")
	return []

func scope(item: Dictionary, index: int, size: int):
	var prior := env
	env = env.duplicate()
	env.merge(item,true)
	env.item = item
	env.i = index
	env.n = size
	return prior

func markup(text: String) -> String:
	var output := ""
	var offset := 0
	while not error:
		var start := text.find("{{#",offset)
		if start<0:
			output += str(expand(text.substr(offset),true))
			break
		output += str(expand(text.substr(offset,start-offset),true))
		var boundary := text.find("}}",start+3)
		if boundary<0: fail("Unclosed repeat block."); return ""
		var name := text.substr(start+3,boundary-start-3).strip_edges()
		var closing := "{{/"+name+"}}"
		var end := text.find(closing,boundary+2)
		if end<0: fail("Missing "+closing+"."); return ""
		var template := text.substr(boundary+2,end-boundary-2)
		var collection := items(name)
		for index in collection.size():
			var item: Dictionary = collection[index]
			if hidden.has(item.get("id")): continue
			var prior = scope(item,index,collection.size())
			output += str(expand(template,true))
			env = prior
			if output.length()>MAX_OUTPUT or error: fail("The interface exceeds the display limit."); return ""
		offset=end+closing.length()
	if output.length()>MAX_OUTPUT: fail("The interface exceeds the display limit.")
	return output if not error else ""

func resolve(value):
	if value is String: return expand(value)
	if value is Array:
		var out := []
		for element in value: out.append(resolve(element))
		return out
	if value is Dictionary:
		var out := {}
		for key in value: out[key]=resolve(value[key])
		return out
	return value

func geometry(templates: Array) -> Array:
	var output := []
	var ids := {}
	# A hidden parent hides its entire subtree, including repeated instances.
	var skip:=hidden.duplicate()
	for depth in 24:
		var changed:=false
		for spec in templates:
			if not skip.has(spec.id) and skip.has(spec.get("parent")):
				skip[spec.id]=true
				changed=true
		if not changed: break
	for spec in templates:
		if skip.has(spec.id): continue
		var list := [{}]
		if spec.has("each"):
			# JSON numbers arrive as floats. A repeat count of 16.0 and
			# the text block {{#16}} describe the same collection.
			var repeat=spec.each
			if preload("res://canvas_document.gd").valid_index(repeat,1,512): repeat=str(int(repeat))
			if not repeat is String: fail("Use a collection name or an integer repeat count from 1 to 512."); return []
			list=items(repeat)
		for index in list.size():
			var item: Dictionary = list[index]
			if hidden.has(item.get("id")): continue
			var prior = scope(item,index,list.size())
			var node: Dictionary = resolve(spec)
			if node.has("each"): node.erase("each")
			env = prior
			if error: return []
			if item.has("id"):
				node.key = item.id
				if node.has("parent") and templates.any(func(t):return t.id==node.parent and t.get("each")==spec.each): node.parent+="/"+str(item.id)
				node.id = str(node.id)+"/"+str(item.id)
				aliases[node.id] = item.id
				if not node.has("label"): node.label = item.get("label",node.id)
			if not node.id is String or ids.has(node.id) or output.size()>=1200:
				fail("Too many or duplicate scene objects.")
				return []
			ids[node.id] = true
			if not hidden.has(node.id): output.append(node)
	return output
