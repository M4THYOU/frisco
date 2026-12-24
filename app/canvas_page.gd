extends RefCounted

# A portable page is versioned alongside the other Canvas snapshots. The model
# supplies source as data. Only the isolated Chromium renderer interprets it.
const LIMIT := 200000
const SCHEMA = {"type":"array","items":{"type":"object","required":["target","title"],"properties":{
	"target":{"type":"string"},"title":{"type":"string"},"html":{"type":"string"},
	"patches":{"type":"array","items":{"type":"object","required":["find","replace"],"properties":{
		"find":{"type":"string"},"replace":{"type":"string"}}}}
}}}
const MOTION = {"type":"object","properties":{
	"intent":{"type":"string","enum":["quiet","expand","recompose","instant"]},
	"anchor":{"type":"string"},
	"sequence":{"type":"array","items":{"type":"string"}},
	"pairs":{"type":"array","items":{"type":"object","required":["from","to"],"properties":{"from":{"type":"string"},"to":{"type":"string"}}}}
}}
const PROMPT = """
For a product landing page, write for the intended customer. Lead with the product and a specific benefit, choose a distinctive visual direction and a clear next action. Keep the opening concise, then carry the source details and specifications into readable sections below. Preserve units and the distinction between observed features, proposals and tested claims. Use a single identifiable, responsive img or inline SVG for the main product visual with its own unique data-cs-id so the user can replace it later. Keep decorative artwork separate. Check headings fit, navigation works and the product is visible on the first screen on phones, laptops and wide desktops.
For NEW product landing pages only, the built-in design system is IBM Carbon Expressive (White). Use it by default, including when asked for "our design system". Explicit user direction, supplied design systems (including DESIGN.md), project branding and existing page styles take precedence. Preserve the selected design when editing. Do not apply this default to other artifacts.
For Carbon use this bundled layout contract: <main class="frisco-carbon"><section class="cs-hero"><div class="cs-copy"><h1>Product name</h1><p>One concise benefit</p><div class="cs-actions">...</div></div><figure class="cs-plate">...</figure></section>...details...</main>. The host already supplies offline IBM Plex Sans, a lightweight headline, a responsive 7/9 split on a 16-column grid, white paper #fff, ink #161616, blue #0f62fe figure field, square charcoal #393939 actions and mobile stacking. Keep these classes and built-in sizing. Put the hero first, with no tall header, spacer or extra viewport-height rules. Make a large, precise white line illustration on the blue field as a direct SVG child with viewBox and data-cs-id. Use distinct short, useful action labels and real destinations. Make each action a direct a or button child with a unique data-cs-id. Keep all requested actions fully visible at 1280x720. Add your own CSS for details, fine rules and small monospaced captions. Avoid invented branding, template labels and verification boilerplate.
Use pages for infographics, posters, diagrams, illustrated explainers and websites, including after project research. An infographic is a designed visual composition. Show the main idea with a legible inline SVG diagram, meaningful connections, or proportional data graphics. Build a clear reading order with concise labels and responsive HTML/CSS. Avoid prose reports, Markdown tables and grids of text cards for these requests. Use work for data exploration tools and application interfaces. Prefer a native document for plain prose. Omit pages for other requests. Each object has target, title and either a complete html string OR patches, never both. Target "new", a blank document ID, or an existing editable page ID. A file or a read-only site stays intact. Make an editable derivative in a new tab. Never claim to have changed a source file or deployed site.
For a small page revision use patches of exact unique literal find and replace strings from the supplied html. Each find must match once in the original source. Use unchanged context around short matches. For a redesign return the full page including styles. Keep the current title unless asked to change it. Deliver tailored, polished, responsive HTML with embedded CSS and inline SVG for graphics. Give meaningful objects stable unique data-cs-id attributes, preserving existing data-cs-id, data-copy and id across edits. Preserve data and unaffected parts. No JavaScript, external URLs, iframes or event handlers. This offline renderer supports CSS, SVG, tables, native controls, details/summary, in-page fragment links and these optional interactions: a button with data-cs-toggle="element-id" toggles that element's hidden state, an input with data-cs-filter="table-id" filters a table, and a th with data-cs-sort sorts its column. Preserve frisco-image- references exactly. They are local embedded image placeholders restored by the host. Keep any actual image references already supplied.
Motion is optional. New results resolve automatically. For a meaningful visual connection in the requested change, use motion.intent "expand" with anchor set to the single stable element ID being replaced, or "recompose" when restructuring an artifact. Use "quiet" for a subtle update or "instant" to skip motion. Keep quick text and style edits immediate. Leave out uncertain correspondences. Use pairs of from and to IDs only to connect corresponding objects whose identity changes (e.g., table row to chart bar). sequence lists up to five IDs for a short stagger. Never include HTML, motion data or implementation details in the conversational reply.
"""

static func valid(value: Dictionary) -> bool:
	return value.get("html") is String and value.html.length()<=LIMIT and not value.html.strip_edges().is_empty() and value.get("sections")==[] and value.get("title") is String and not value.title.strip_edges().is_empty() and value.title.length()<=180

# Early validation gives the author feedback. The isolated renderer is the
# actual security boundary and independently rebuilds a safe DOM.
static var executable := RegEx.create_from_string(r"(?i)<\s*(script|iframe|object|embed)\b|<[^<>]*\son[a-z]+\s*=")
static var metadata := RegEx.create_from_string(r"(?is)<!--.*?-->|<(style|title|head)\b[^>]*>.*?</\1\s*>|<(?:!doctype|/?html|/?body|meta|link)\b[^>]*>")
static func authorable(value: Dictionary) -> bool:
	if not valid(value) or executable.search(value.html): return false
	return not metadata.sub(value.html,"",true).strip_edges().is_empty()

static func motion(value) -> Dictionary:
	if not value is Dictionary: return {}
	var plan := {"pairs":[],"sequence":[]}
	if value.get("intent") in ["quiet","expand","recompose","instant"]: plan.intent = value.intent
	if value.get("anchor") is String: plan.anchor = value.anchor.left(128)
	if value.get("sequence") is Array:
		for key in value.sequence.slice(0,5):
			if key is String: plan.sequence.append(key.left(128))
	if value.get("pairs") is Array:
		for link in value.pairs.slice(0,48):
			if link is Dictionary and link.get("from") is String and link.get("to") is String:
				plan.pairs.append({"from":link.from.left(128),"to":link.to.left(128)})
	return plan

# Exact source ranges are resolved against the snapshot the model saw. Rebase
# them through later changes in order. Never search a different page for a
# convenient replacement string, even if it happens to occur exactly once.
static func spans(source: String, patches: Array) -> Array:
	if patches.size()>64: return []
	var result := []
	for patch in patches:
		if not patch is Dictionary or not patch.get("find") is String or not patch.get("replace") is String: return []
		var start := source.find(patch.find)
		if not patch.find or start<0 or source.find(patch.find,start+1)>=0: return []
		# A model may quote a whole rule or paragraph just to anchor one
		# change. Record the actual write, excluding the shared context.
		var delta := difference(patch.find,patch.replace,source,start)
		if delta: result.append(delta[0])
	result.sort_custom(func(a,b): return a.start<b.start)
	for i in range(1,result.size()):
		if result[i].start<result[i-1].end or result[i].start==result[i-1].start: return []
	return result

static func rebase(ranges: Array, journal: Array, revision: int, author: int) -> String:
	if not journal or journal[0].revision>revision+1: return "stale"
	var conflict := ""
	for entry in journal:
		if entry.revision<=revision: continue
		for span in ranges:
			var offset := 0
			for other in entry.get("ranges",entry.keys):
				if other is Dictionary:
					var same_insertion: bool = span.end==span.start and other.end==other.start and span.start==other.start
					if not same_insertion and other.end<=span.start:
						offset += other.replace.length()-other.find.length()
						continue
					if not same_insertion and other.start>=span.end: continue
				elif other=="title": continue
				if not entry.author or entry.author>=author: return "stale"
				conflict = "replan"
			span.start += offset
			span.end += offset
	return conflict

static func splice(source: String, ranges: Array) -> String:
	var cursor := 0
	var next := ""
	for span in ranges:
		if span.start<cursor or source.substr(span.start,span.end-span.start)!=span.find: return ""
		next += source.substr(cursor,span.start-cursor)+span.replace
		cursor = span.end
		if next.length()>LIMIT: return ""
	return next+source.substr(cursor)

# The model sometimes returns the whole page for a one-word change. Preserve
# its exact edit interval too, so it can coexist with a distant concurrent
# edit. Multiple edits become one conservative interval, never guessed hunks.
static var word := RegEx.create_from_string(r"\G[\p{L}\p{M}\p{N}_.%#-]+")
static func difference(before: String, after: String, source := "", offset := 0) -> Array:
	if before==after: return []
	var common := mini(before.length(),after.length())
	var left := 0
	var limit := common
	while left<limit:
		var mid := (left+limit+1)/2
		if before.left(mid)==after.left(mid): left=mid
		else: limit=mid-1
	var right := 0
	limit = common-left
	while right<limit:
		var mid := (right+limit+1)/2
		if before.right(mid)==after.right(mid): right=mid
		else: limit=mid-1
	# Keep each value atomic. A character diff would merge 60 → 40 and
	# 60 → 62 into 42, or combine unrelated halves of a color or word.
	if not source: source = before
	var start := offset+left
	var end := offset+before.length()-right
	var inserted := after.substr(left,after.length()-left-right)
	var from := start
	var to := end
	if start>0 and (word.search(source,start) or word.search(inserted)):
		var prefix := word.search(source.left(start).reverse())
		if prefix: from -= prefix.get_end()
	if end<source.length() and ((end>0 and word.search(source,end-1)) or (inserted and word.search(inserted,inserted.length()-1))):
		var suffix := word.search(source,end)
		if suffix: to = suffix.get_end()
	return [{"start":from,"end":to,"find":source.substr(from,to-from),
		"replace":source.substr(from,start-from)+inserted+source.substr(end,to-end)}]

static func make(spec: Dictionary, base: Dictionary, document, author: int) -> Dictionary:
	if not spec.get("title") is String or not spec.get("html","") is String or not spec.get("patches",[]) is Array: return {}
	var html: String = spec.get("html","")
	var title: String = spec.title.strip_edges()
	var keys := ["*"]
	var patches: Array = spec.get("patches",[])
	if html.length()>LIMIT: return {}
	if patches:
		if html or not base.get("html") or not document: return {}
		keys = spans(base.html,patches)
		if not keys: return {}
	elif html and document and base.get("html"):
		keys = difference(base.html,html)
	if not "*" in keys:
		if base.revision!=document.revision:
			var error := rebase(keys,document.journal,base.revision,author)
			if error: return {"conflict":error}
		html = splice(document.source(),keys)
		if title==base.title or title.is_empty():
			title = document.doc.title
		else:
			if document.doc.title!=base.title: return {"conflict":"stale"}
			keys.append("title")
	elif document and base.revision!=document.revision:
		var status: int = document.overlap(base.revision,author,keys)
		return {"conflict":"replan" if status==1 else "stale"}
	if not title: title = base.get("title","")
	var value := {"title":title,"html":html,"sections":[]}
	if not authorable(value): return {}
	return {"value":value,"keys":keys}
