#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/godot.hpp>
#include <dirent.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
using namespace godot;

// All names come from readdir. Pin the chosen root and resolve beneath it
// in one syscall, even when a directory gets replaced during a read.
class FriscoFolder : public RefCounted {
    GDCLASS(FriscoFolder, RefCounted)
    int root = -1;
    static String version(const struct stat &s) {
        return String::num_int64(s.st_dev) + ":" + String::num_uint64(s.st_ino) + ":" +
            String::num_int64(s.st_mtimespec.tv_sec) + ":" + String::num_int64(s.st_mtimespec.tv_nsec);
    }
    static int flags() { return O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY; }
    int child(String name, int extra) const {
        if (root < 0 || name.begins_with("/") || name.begins_with(".") || name.contains("/.")) return -1;
        return openat(root, name.is_empty() ? "." : name.utf8().get_data(), flags() | extra);
    }
protected:
    static void _bind_methods() {
        ClassDB::bind_method(D_METHOD("attach","path"), &FriscoFolder::attach);
        ClassDB::bind_method(D_METHOD("stamp","name"), &FriscoFolder::stamp);
        ClassDB::bind_method(D_METHOD("entries","name"), &FriscoFolder::entries);
        ClassDB::bind_method(D_METHOD("read_text","name","limit"), &FriscoFolder::read_text);
    }
public:
    ~FriscoFolder() { if (root >= 0) close(root); }
    String attach(String path) {
        // macOS aliases used by temp directories.
        if (path.begins_with("/var/") || path.begins_with("/tmp/")) path = "/private" + path;
        if (root >= 0) return {};
        root = open(path.utf8().get_data(), flags() | O_DIRECTORY);
        struct stat s;
        return root < 0 || fstat(root,&s) ? String() :
            String::num_int64(s.st_dev) + ":" + String::num_uint64(s.st_ino);
    }
    String stamp(String name) const {
        int fd = child(name,0);
        if (fd < 0) return {};
        struct stat s;
        String result = fstat(fd,&s) ? String() : version(s);
        close(fd);
        return result;
    }
    Dictionary entries(String name) const {
        int fd = child(name,O_DIRECTORY);
        if (fd < 0) return {};
        DIR *dir = fdopendir(fd);
        if (!dir) { close(fd); return {}; }
        Dictionary out;
        while (auto *entry = readdir(dir)) {
            if (entry->d_name[0]=='.') continue;
            if (entry->d_type==DT_DIR || entry->d_type==DT_REG)
                out[String::utf8(entry->d_name)] = entry->d_type==DT_DIR;
        }
        closedir(dir);
        return out;
    }
    Dictionary read_text(String name, int limit) const {
        int fd = child(name,0);
        if (fd < 0) return {};
        struct stat s, after;
        Dictionary out;
        if (!fstat(fd,&s) && S_ISREG(s.st_mode) && s.st_nlink==1 && s.st_size<=limit) {
            PackedByteArray data;
            data.resize(s.st_size);
            if ((!s.st_size || read(fd,data.ptrw(),s.st_size)==s.st_size) &&
                !fstat(fd,&after) && version(s)==version(after) &&
                (!s.st_size || !memchr(data.ptr(),0,s.st_size))) {
                String text;
                if (!s.st_size || text.parse_utf8((const char*)data.ptr(),s.st_size)==OK) {
                    out["text"]=text;
                    out["version"]=version(s);
                    out["bytes"]=s.st_size;
                }
            }
        }
        close(fd);
        return out;
    }
};

extern "C" GDExtensionBool GDE_EXPORT folder_init(GDExtensionInterfaceGetProcAddress proc,
        GDExtensionClassLibraryPtr lib, GDExtensionInitialization *init) {
    GDExtensionBinding::InitObject binding(proc,lib,init);
    binding.register_initializer([](ModuleInitializationLevel level) {
        if (level==MODULE_INITIALIZATION_LEVEL_SCENE) ClassDB::register_class<FriscoFolder>();
    });
    binding.register_terminator([](ModuleInitializationLevel){});
    binding.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);
    return binding.init();
}
