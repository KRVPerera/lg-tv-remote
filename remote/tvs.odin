package main

// The saved TVs and the file they are kept in. Only the window thread uses these.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"

MAX_TVS :: 6 // as many as fit in the menu
MAX_NAME :: 24
NO_NAME :: "LG TV" // shown until a TV has a name of its own

TV :: struct {
	name:      string,
	ip:        string,
	mac:       string, // needed to turn the TV on
	clientKey: string,
}

// The current TV is at the top level, which is where the scripts look for it.
Settings :: struct {
	name:      string,
	ip:        string,
	mac:       string,
	clientKey: string,
	others:    []TV,
}

tvs: [dynamic]TV
current: int
settings_path: string
settings_broken: bool // the file is there but could not be understood

clone_tv :: proc(tv: TV) -> TV {
	return {strings.clone(tv.name), strings.clone(tv.ip), strings.clone(tv.mac), strings.clone(tv.clientKey)}
}

free_tv :: proc(tv: TV) {
	delete(tv.name)
	delete(tv.ip)
	delete(tv.mac)
	delete(tv.clientKey)
}

set_string :: proc(target: ^string, value: string) {
	copied := strings.clone(value)
	delete(target^)
	target^ = copied
}

load_tvs :: proc() {
	dir, dir_err := os.get_executable_directory(context.temp_allocator)
	if dir_err != nil do return
	project := fmt.tprintf("%s/../../scripts", dir)
	in_project := fmt.tprintf("%s/lg-tv-key.json", project)
	beside_app := fmt.tprintf("%s/lg-tv-key.json", dir)

	// Where a new file goes if there is none yet
	settings_path = strings.clone(os.is_directory(project) ? in_project : beside_app)
	for path in ([?]string{in_project, beside_app}) {
		data, err := os.read_entire_file(path, context.temp_allocator)
		if err != nil do continue
		set_string(&settings_path, path)

		saved: Settings
		if json.unmarshal(data, &saved, allocator = context.temp_allocator) != nil {
			settings_broken = true
			return
		}
		add :: proc(tv: TV) {
			if tv.ip == "" || tv.clientKey == "" || len(tvs) >= MAX_TVS do return
			tv := tv
			if tv.name == "" do tv.name = NO_NAME
			append(&tvs, clone_tv(tv))
		}
		add({saved.name, saved.ip, saved.mac, saved.clientKey})
		for tv in saved.others do add(tv)
		return
	}
}

// Writes a new file and then swaps it in, so a crash can't leave half a file.
save_tvs :: proc() -> bool {
	saved: Settings
	others := make([dynamic]TV, context.temp_allocator)
	for tv, i in tvs {
		if i == current {
			saved = {name = tv.name, ip = tv.ip, mac = tv.mac, clientKey = tv.clientKey}
		} else {
			append(&others, tv)
		}
	}
	saved.others = others[:]
	data, err := json.marshal(saved, {pretty = true, use_spaces = true, spaces = 2}, context.temp_allocator)
	if err != nil do return false

	base := strings.trim_suffix(settings_path, ".json")
	if settings_broken {
		if os.rename(settings_path, fmt.tprintf("%s.broken.json", base)) != nil do return false
		settings_broken = false
	}
	fresh := fmt.tprintf("%s.new.json", base)
	if os.write_entire_file(fresh, data) != nil do return false
	return os.rename(fresh, settings_path) == nil
}

// The same TV is recognised by its hardware address, or else by its address.
find_saved :: proc(ip, mac: string) -> int {
	if mac != "" {
		for tv, i in tvs do if strings.equal_fold(tv.mac, mac) do return i
	}
	for tv, i in tvs do if tv.ip == ip && (mac == "" || tv.mac == "") do return i
	return -1
}

// Keeps what the window's font can show, and shortens long names.
clean_name :: proc(name: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	count := 0
	for r in strings.trim_space(name) {
		if r < 32 || (r >= 127 && r < 160) || r > 255 do continue
		if count == MAX_NAME do break
		strings.write_rune(&b, r)
		count += 1
	}
	return strings.trim_space(strings.to_string(b))
}
