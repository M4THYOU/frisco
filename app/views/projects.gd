extends RefCounted

var ui
var store

func _init(workspace):
	ui = workspace
	store = ui.project

func actions(menu):
	if not store.enabled: return
	ui.row(menu,store.title,"Folder",settings,true).tooltip_text = store.title+" · Project settings"
	ui.row(menu,"New project","Plus",store.switch_to,false,13,"⌘ N")
	ui.row(menu,"Open project…","History",choose,false,13,"⇧ ⌘ O")
	ui.row(menu,"Add folder…","FolderPlus",pick_folder)
	ui.panel(menu,ui.LINE).custom_minimum_size.y = 1

func choose():
	if not store.enabled: return
	store.save()
	var items = ui.dialog("Open project")
	ui.row(items,"New project","Plus",store.switch_to,false,13,"⌘ N")
	var search = ui.field(items,"Search projects")
	ui.label_at(items,"Recent projects",13,ui.DIM,550)
	var list = ui.results(items)
	var entries: Array = store.recent()
	var filter_list := func(query: String):
		ui.clear_children(list)
		for entry in entries:
			if not query.strip_edges().to_lower() in entry.name.to_lower(): continue
			var current: bool = entry.id==store.id
			ui.row(list,entry.name,"Check" if current else "Folder",store.switch_to.bind(entry.id),current)
	filter_list.call("")
	search.text_changed.connect(filter_list)

func settings():
	var items = ui.dialog("Project settings")
	var input = ui.field(items,"Project name")
	input.max_length = 100
	input.text = store.title
	input.select_all()
	var rename := func():
		if not input.text.strip_edges(): return
		store.title = input.text.strip_edges()
		ui.get_window().title = store.title+" — Frisco"
		if store.save(): ui.close_dialog()
	ui.row(items,"Rename project","Pencil",rename)
	input.text_submitted.connect(rename.unbind(1))
	ui.row(items,"Add folder…","FolderPlus",pick_folder)
	folder_rows(items)
	ui.note(items,"Chat, drafts, file links and views save locally on this Mac. Files stay in their original folders.")

func folder_rows(items):
	for path in store.folders:
		ui.row(items,path.get_file() if path.get_file() else path,"Folder",open_folder.bind(path)).tooltip_text = path

func pick_folder():
	ui.close_dialog()
	var picker := make_folder_picker()
	picker.popup_centered_ratio()

func make_folder_picker() -> FileDialog:
	var picker := FileDialog.new()
	picker.access = FileDialog.ACCESS_FILESYSTEM
	picker.file_mode = FileDialog.FILE_MODE_OPEN_DIR
	picker.title = "Add folder"
	picker.use_native_dialog = true
	ui.add_child(picker)
	picker.current_dir = OS.get_environment("HOME")
	picker.canceled.connect(picker.queue_free)
	picker.dir_selected.connect(func(path: String):
		picker.queue_free()
		add_folder(path))
	return picker

func folder_error(message: String):
	var items = ui.dialog("Couldn’t add folder")
	ui.note(items,message)
	ui.row(items,"Try again…","FolderPlus",pick_folder)

func refresh_folders():
	if ui.canvas.document.doc.sections.is_empty(): ui.canvas.render()

func add_folder(path: String, show := true):
	if not store.enabled: return
	path = path.simplify_path()
	if not path.is_absolute_path() or not DirAccess.open(path):
		folder_error("Frisco couldn’t open "+path+". Check its location and your access to it.")
		return
	var added: bool = not store.folders.has(path)
	if added:
		store.folders.append(path)
		store.suggest(path.get_file())
		refresh_folders()
		if not store.save(): return
	if show: open_folder(path)

func open_folder(path: String):
	ui.close_dialog()
	ui.select_tab(ui.tabs.open_folder(path))
	store.save()

func folder_actions(menu, id: String):
	ui.row(menu,"Show in Finder","Folder",func():
		ui.close_dialog()
		OS.shell_show_in_file_manager(ui.tabs.folders[id].path,true))
	ui.row(menu,"Remove folder from project","X",remove_folder.bind(id))

func remove_folder(id: String):
	var path: String = ui.tabs.folders[id].path
	store.folders.erase(path)
	for run in ui.current.runs.values():
		if run.project_tools.roots.values().any(func(root):return root.path==path):
			ui.work.cancel(run.id,"Folder access removed.")
	ui.close_tab(id,false)
	ui.tabs.closed.erase(id)
	ui.tabs.folders.erase(id)
	refresh_folders()
	store.save()

# Keep task cleanup alive if the user closes the tab during a scan.
func scan(view, path: String, generation: int, depth: int):
	var result := {}
	var tree: SceneTree = ui.get_tree()
	var task := WorkerThreadPool.add_task(scan_folder.bind(path,ui.FILE_TYPES,depth,result))
	while not WorkerThreadPool.is_task_completed(task):
		await tree.process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	if is_instance_valid(view) and view.is_inside_tree() and view.generation==generation:
		view.loaded(path,result)

static func scan_folder(path: String, types: Array, depth: int, result: Dictionary):
	var folder := FriscoFolder.new()
	if not folder.attach(path): return
	result.stamp = folder.stamp("")
	var entries := folder.entries("")
	var names := entries.keys()
	names.sort_custom(func(a,b): return a.naturalnocasecmp_to(b)<0)
	result.directories = []
	result.files = []
	for name in names:
		if entries[name]:
			if name not in ["__pycache__","node_modules"]:
				result.directories.append([name,depth,path.path_join(name),"Folder"])
		elif name.get_extension().to_lower() in types:
			result.files.append([name,depth,path.path_join(name),"FileText"])
	result.total = result.directories.size()+result.files.size()
	result.website = entries.has("index.html") or entries.has("package.json")

func watch(view, stamps: Dictionary):
	var tree: SceneTree = ui.get_tree()
	var changes := {}
	var task := WorkerThreadPool.add_task(func():
		for path in stamps:
			var folder := FriscoFolder.new()
			var stamp := folder.stamp("") if folder.attach(path) else ""
			if stamp!=stamps[path]: changes[path]=true)
	while not WorkerThreadPool.is_task_completed(task): await tree.process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	if is_instance_valid(view) and view.is_inside_tree(): view.changed_folders(changes)
