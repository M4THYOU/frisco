extends RefCounted

# Only rectangular Markdown tables and single-line CSV/TSV records.
# Never silently drop a malformed row from a calculation.
static func cells(line: String, separator: String) -> Array:
	var fields := []
	if separator=="|":
		if line.contains("\\|"): return []
		for part in line.strip_edges().trim_prefix("|").trim_suffix("|").split("|"):
			fields.append(part.strip_edges())
	elif not line.contains('"'):
		for part in line.split(separator): fields.append(part.strip_edges())
	else:
		var field := ""
		var quoted := false
		var i := 0
		while i<line.length():
			var c := line[i]
			if c=='"':
				if quoted and line.substr(i,2)=='""':
					field+='"'
					i+=1
				else: quoted=not quoted
			elif c==separator and not quoted:
				fields.append(field.strip_edges())
				field=""
			else: field+=c
			i+=1
		if quoted: return []
		fields.append(field.strip_edges())
	return fields

static func tables(lines: PackedStringArray, ext: String) -> Array:
	var found := []
	if ext in ["csv","tsv"]:
		var sep := "," if ext=="csv" else "\t"
		found.append({"line":1,"columns":cells(lines[0],sep),"rows":lines.size()-1})
	elif ext in ["md","markdown"]:
		var divider := RegEx.create_from_string(r"^\s*\|?\s*:?-+:?\s*(?:\|\s*:?-+:?\s*)+\|?\s*$")
		for i in range(1,lines.size()):
			if not lines[i].contains("|") or not divider.search(lines[i]): continue
			var end := i+1
			while end<lines.size() and lines[end].contains("|"): end+=1
			found.append({"line":i,"columns":cells(lines[i-1],"|"),"rows":end-i-1})
	return found

static func query(lines: PackedStringArray, ext: String, args: Dictionary) -> Dictionary:
	var sep := "," if ext=="csv" else ("\t" if ext=="tsv" else "|")
	var op: String = args.get("op","")
	var column: String = args.get("column","")
	for table in tables(lines,ext):
		if table.line!=args.get("line",1): continue
		var where: Dictionary=args.get("filter",{})
		var match_index := -1
		if where:
			var key: String=where.keys()[0]
			if table.columns.count(key)!=1: return {"error":"Choose a unique filter column."}
			match_index=table.columns.find(key)
		var matched := 0
		var index: int = table.columns.find(column)
		if op!="count" and (index<0 or table.columns.count(column)!=1): return {"error":"Choose a unique column from read."}
		var start: int = table.line+int(sep=="|")
		var numeric := RegEx.create_from_string(r"^([+-]?(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?)\s*([^\d\s,.:]*)$")
		var duration := RegEx.create_from_string(r"^(?:\d+:)?[0-5]?\d:[0-5]\d$")
		var valid := 0
		var best := 0.0
		var sum := 0.0
		var unit := ""
		var winner := {}
		var ties := 0
		for i in range(start,start+table.rows):
			var row := cells(lines[i],sep)
			if row.size()!=table.columns.size(): return {"error":"Malformed record at line %d."%(i+1)}
			if match_index>=0 and row[match_index]!=where.values()[0]: continue
			matched+=1
			if op=="count": continue
			var raw: String = row[index]
			var number := numeric.search(raw)
			var value: float
			var suffix: String
			if number:
				value=number.get_string(1).replace(",","").to_float()
				suffix=number.get_string(2)
			elif duration.search(raw):
				var time := raw.split(":")
				value=int(time[-2])*60+int(time[-1])
				if time.size()==3: value+=int(time[0])*3600
				suffix="seconds"
			else: continue
			if valid and unit!=suffix: return {"error":"Mixed units. No combined result."}
			unit=suffix
			sum+=value
			if not valid or (value>best if op=="max" else value<best):
				best=value
				ties=0
				winner={"line":i+1,"record":lines[i].left(600)}
			if value==best: ties+=1
			valid+=1
		if op=="count": return {"rows":table.rows,"matched":matched,"value":matched}
		if not valid: return {"error":"No matching numeric or duration values."}
		var result := {"rows":table.rows,"valid":valid,"matched":matched,"excluded":matched-valid,"unit":unit,"value":best}
		if op=="sum": result.value=sum
		elif op=="mean": result.value=sum/valid
		else:
			result.winner=winner
			result.ties=ties
		return result
	return {"error":"Use the table header line returned by read."}
