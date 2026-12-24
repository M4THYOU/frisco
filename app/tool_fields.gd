extends RefCounted

# Only inert, authored pages participate. Never expose text entered in a
# web form to the model. New control values are applied as state, never code.
static func property(field: Dictionary) -> String:
	if field.get("disabled"): return ""
	if field.get("tag")=="details": return "open"
	if field.get("tag")=="button": return "expanded" if field.get("toggle") else ""
	if field.get("type") in ["checkbox","radio"]: return "checked"
	if field.get("tag")=="select" and field.get("selected") is Array: return "selected"
	if field.get("tag") in ["input","select","textarea"]: return "value"
	return ""

static func describe(record: Dictionary,private_data: bool) -> Array:
	var fields:=[]
	for pair in record.get("fields",[]):
		var item: Dictionary=pair[1]
		var key:=property(item)
		if not key or fields.size()>=80: continue
		var info:={"id":pair[0],"type":item.get("type",item.tag)}
		if key in ["checked","open","expanded"]: info.value=item.get(key)
		if not private_data:
			if item.has("choices"): info.choices=item.choices
			if item.get("type") in ["range","number"]:
				info.min=item.get("min")
				info.max=item.get("max")
				info.value=item.get("value")
		fields.append(info)
	return fields

static func update(record: Dictionary,values) -> Dictionary:
	if not values is Dictionary or not values or values.size()>80: return {"error":"Identify the controls and their values."}
	var next:=record.duplicate(true)
	var fields:={}
	for pair in next.get("fields",[]): fields[pair[0]]=pair[1]
	for name in values:
		var item: Dictionary=fields.get(name,{})
		var key:=property(item)
		var value=values[name]
		if not key: return {"error":"This control is absent or disabled."}
		if key in ["checked","open","expanded"]:
			if not value is bool: return {"error":"Use true or false for this control."}
			if value and item.get("type")=="radio" and item.get("group"):
				for other in fields.values():
					if other.get("group")==item.group: other.checked=false
			item[key]=str(value) if key=="expanded" else value
		elif key=="selected":
			if not value is Array or not value.all(func(v):return v in item.get("choices",[])):
				return {"error":"Use available options only."}
			item.selected=value
		else:
			if not (value is String or value is float or value is int) or str(value).length()>4096: return {"error":"Use a short text or number."}
			if item.has("choices") and str(value) not in item.choices: return {"error":"Select an available value."}
			if item.get("type") in ["range","number"]:
				if not str(value).is_valid_float() or not is_finite(float(value)) or (item.get("min") and float(value)<float(item.min)) or (item.get("max") and float(value)>float(item.max)):
					return {"error":"Use a number in this control’s range."}
			item.value=str(value)
	return next

static func same_values(left: Dictionary,right: Dictionary) -> bool:
	var a: Array=left.get("fields",[])
	var b: Array=right.get("fields",[])
	if a.size()!=b.size(): return false
	for i in a.size():
		var key:=property(a[i][1])
		if a[i][0]!=b[i][0] or key!=property(b[i][1]) or a[i][1].get(key)!=b[i][1].get(key): return false
	return true
