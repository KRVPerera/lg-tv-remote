package main

// Finds LG TVs on the home network and pairs with them. Each search or pairing
// runs on its own short-lived thread and reports through `finder`.

import "base:runtime"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sync"
import win "core:sys/windows"
import "core:thread"
import "core:time"

foreign import iphlpapi "system:Iphlpapi.lib"

@(default_calling_convention = "system")
foreign iphlpapi {
	SendARP :: proc(destination, source: u32, mac: rawptr, length: ^win.DWORD) -> win.DWORD ---
}

// Tests can point these at a pretend TV.
SEARCH_HOST :: #config(SEARCH_HOST, "239.255.255.250")
SEARCH_PORT :: #config(SEARCH_PORT, 1900)

SEARCH_TARGET :: "urn:lge-com:service:webos-second-screen:1"
SEARCH_TIME :: 4 * time.Second
PAIR_TIME :: 60 // seconds to accept the message on the TV
IP_MULTICAST_IF :: 9
MAX_FOUND :: 4

PAIR_REQUEST :: `{"type":"register","id":"pair","payload":{"forcePairing":false,"pairingType":"PROMPT","manifest":{"manifestVersion":1,"appVersion":"1.0","permissions":["LAUNCH","CONTROL_AUDIO","CONTROL_POWER","CONTROL_INPUT_TV","CONTROL_INPUT_MEDIA_PLAYBACK","READ_INSTALLED_APPS","READ_INPUT_DEVICE_LIST","READ_RUNNING_APPS","WRITE_NOTIFICATION_TOAST","CONTROL_MOUSE_AND_KEYBOARD","CONTROL_INPUT_TEXT","CONTROL_INPUT_JOYSTICK","READ_TV_CHANNEL_LIST","READ_CURRENT_CHANNEL","READ_SETTINGS","WRITE_SETTINGS","READ_UPDATE_INFO","READ_NETWORK_STATE","CONTROL_TV_SCREEN"]}}}`

// Text that can be copied between threads.
Text :: struct {
	data: [256]u8,
	len:  int,
}

to_text :: proc(s: string) -> (t: Text) {
	t.len = copy(t.data[:], s)
	return
}

text_of :: proc(t: ^Text) -> string {
	return string(t.data[:t.len])
}

Found :: struct {
	name, ip, mac, key: Text, // key is only filled in by pairing
}

Finder_State :: enum {
	Idle,
	Searching,
	Pairing,
	Paired,
}

Finder :: struct {
	job:     int, // goes up when a job starts or is cancelled, so old jobs are ignored
	state:   Finder_State,
	message: Text,
	found:   [MAX_FOUND]Found,
	count:   int,
	paired:  Found,
}

finder: Finder
finder_mutex: sync.Mutex

Job :: struct {
	id:       int,
	ip, name: Text,
}

// ---- called from the window thread ----

get_finder :: proc() -> Finder {
	sync.mutex_lock(&finder_mutex)
	defer sync.mutex_unlock(&finder_mutex)
	return finder
}

stop_finder :: proc(message := "") {
	sync.mutex_lock(&finder_mutex)
	defer sync.mutex_unlock(&finder_mutex)
	finder.job += 1
	finder.state = .Idle
	finder.message = to_text(message)
}

start_job :: proc(state: Finder_State, message: string, work: proc(job: ^Job), ip := "", name := "") {
	job := new(Job)
	job.ip = to_text(ip)
	job.name = to_text(name)

	sync.mutex_lock(&finder_mutex)
	finder.job += 1
	finder.state = state
	finder.message = to_text(message)
	if state == .Searching do finder.count = 0
	job.id = finder.job
	sync.mutex_unlock(&finder_mutex)

	// Passing a context stops the thread from freeing the shared temporary memory.
	if thread.create_and_start_with_poly_data2(job, work, run_job, context, self_cleanup = true) == nil {
		free(job)
		stop_finder("Could not start")
	}
}

start_search :: proc() {
	start_job(.Searching, "Searching...", search)
}

start_pairing :: proc(ip, name: string) {
	start_job(.Pairing, "Contacting the TV...", pair, ip, name)
}

// ---- search and pairing threads ----

run_job :: proc(job: ^Job, work: proc(job: ^Job)) {
	temp: runtime.Default_Temp_Allocator
	runtime.default_temp_allocator_init(&temp, 256 * 1024, context.allocator)
	defer runtime.default_temp_allocator_destroy(&temp)
	context.temp_allocator = runtime.default_temp_allocator(&temp)
	work(job)
	free(job)
}

job_cancelled :: proc(job: ^Job) -> bool {
	sync.mutex_lock(&finder_mutex)
	defer sync.mutex_unlock(&finder_mutex)
	return finder.job != job.id
}

report :: proc(job: ^Job, state: Finder_State, message: string) {
	sync.mutex_lock(&finder_mutex)
	defer sync.mutex_unlock(&finder_mutex)
	if finder.job != job.id do return
	finder.state = state
	finder.message = to_text(message)
}

search :: proc(job: ^Job) {
	data: win.WSADATA
	if win.WSAStartup(0x0202, &data) != 0 {
		report(job, .Idle, "Could not search the network")
		return
	}
	defer win.WSACleanup()
	s := win.socket(win.AF_INET, win.SOCK_DGRAM, 0)
	if s == win.INVALID_SOCKET {
		report(job, .Idle, "Could not search the network")
		return
	}
	defer win.closesocket(s)
	wait: win.DWORD = 250
	win.setsockopt(s, win.SOL_SOCKET, win.SO_RCVTIMEO, &wait, size_of(wait))

	started := time.tick_now()
	sent, count := 0, 0
	for time.tick_since(started) < SEARCH_TIME && !job_cancelled(job) {
		// Ask twice, because these messages can get lost.
		if time.tick_since(started) >= time.Duration(sent) * time.Second && sent < 2 {
			ask_network(s)
			sent += 1
		}

		buffer: [2048]u8
		from: win.sockaddr_in
		from_size: i32 = size_of(from)
		n := win.recvfrom(s, &buffer, len(buffer), 0, cast(^win.SOCKADDR_STORAGE_LH)&from, &from_size)
		if n <= 0 do continue
		reply := string(buffer[:n])
		if header(reply, "ST") != SEARCH_TARGET do continue

		b := transmute([4]u8)from.sin_addr.s_addr
		ip := fmt.tprintf("%d.%d.%d.%d", b[0], b[1], b[2], b[3])
		if already_found(ip) do continue

		tv := Found {
			ip   = to_text(ip),
			name = to_text(tv_name(ip, header(reply, "LOCATION"))),
			mac  = to_text(mac_address(ip)),
		}
		sync.mutex_lock(&finder_mutex)
		if finder.job == job.id && finder.count < MAX_FOUND {
			finder.found[finder.count] = tv
			finder.count += 1
		}
		count = finder.count
		sync.mutex_unlock(&finder_mutex)
	}
	report(job, .Idle, count == 0 ? "No LG TVs found. Is the TV on?" : "")
}

already_found :: proc(ip: string) -> bool {
	sync.mutex_lock(&finder_mutex)
	defer sync.mutex_unlock(&finder_mutex)
	for i in 0 ..< finder.count do if text_of(&finder.found[i].ip) == ip do return true
	return false
}

// Sends the question out through every network this computer is on.
ask_network :: proc(s: win.SOCKET) {
	question := fmt.tprintf(
		"M-SEARCH * HTTP/1.1\r\nHOST: %s:%d\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: %s\r\n\r\n",
		SEARCH_HOST, SEARCH_PORT, SEARCH_TARGET,
	)
	host, _ := parse_ip(SEARCH_HOST)
	to: win.sockaddr_in
	to.sin_family = u16(win.AF_INET)
	to.sin_port = SEARCH_PORT
	to.sin_addr.s_addr = transmute(u32)host

	name: [256]u8
	if win.gethostname(raw_data(name[:]), len(name)) != 0 do return
	hints: win.ADDRINFOA
	hints.ai_family = win.AF_INET
	list: ^win.ADDRINFOA
	if win.getaddrinfo(cstring(raw_data(name[:])), nil, &hints, &list) != 0 do return
	defer win.freeaddrinfo(list)
	for entry := list; entry != nil; entry = entry.ai_next {
		local := (cast(^win.sockaddr_in)entry.ai_addr).sin_addr.s_addr
		win.setsockopt(s, win.IPPROTO_IP, IP_MULTICAST_IF, &local, size_of(local))
		win.sendto(s, raw_data(question), i32(len(question)), 0, cast(^win.SOCKADDR_STORAGE_LH)&to, size_of(to))
	}
}

header :: proc(reply, name: string) -> string {
	rest := reply
	for line in strings.split_lines_iterator(&rest) {
		colon := strings.index_byte(line, ':')
		if colon > 0 && strings.equal_fold(strings.trim_space(line[:colon]), name) {
			return strings.trim_space(line[colon + 1:])
		}
	}
	return ""
}

mac_address :: proc(ip: string) -> string {
	address, ok := parse_ip(ip)
	if !ok do return ""
	mac: [8]u8
	length: win.DWORD = size_of(mac)
	if SendARP(transmute(u32)address, 0, &mac, &length) != 0 || length != 6 do return ""
	return fmt.tprintf("%02X-%02X-%02X-%02X-%02X-%02X", mac[0], mac[1], mac[2], mac[3], mac[4], mac[5])
}

// The name set on the TV itself. Only the port and path of the link are used,
// so the request always goes to the device that answered.
tv_name :: proc(ip, link: string) -> string {
	scheme := strings.index(link, "://")
	if scheme < 0 do return NO_NAME
	rest := link[scheme + 3:]
	path := "/"
	if slash := strings.index_byte(rest, '/'); slash >= 0 {
		path = rest[slash:]
		rest = rest[:slash]
	}
	port := 80
	if colon := strings.last_index_byte(rest, ':'); colon >= 0 {
		value, ok := strconv.parse_int(rest[colon + 1:], 10)
		if !ok || value < 1 || value > 65535 do return NO_NAME
		port = value
	}

	page := http_get(ip, port, path)
	open := strings.index(page, "<friendlyName>")
	if open < 0 do return NO_NAME
	name := page[open + len("<friendlyName>"):]
	close := strings.index(name, "</")
	if close < 0 do return NO_NAME
	name = name[:close]
	for pair in ([?][2]string{{"&lt;", "<"}, {"&gt;", ">"}, {"&quot;", `"`}, {"&apos;", "'"}, {"&amp;", "&"}}) {
		name, _ = strings.replace_all(name, pair[0], pair[1], context.temp_allocator)
	}
	name = clean_name(strings.trim_prefix(strings.trim_space(name), "[LG] webOS TV"))
	return name == "" ? NO_NAME : name
}

http_get :: proc(host: string, port: int, path: string) -> string {
	session := win.WinHttpOpen(nil, win.WINHTTP_ACCESS_TYPE_NO_PROXY, nil, nil, 0)
	if session == nil do return ""
	defer win.WinHttpCloseHandle(session)
	WinHttpSetTimeouts(session, 1500, 1500, 1500, 1500)
	connection := win.WinHttpConnect(session, win.utf8_to_wstring(host), win.INTERNET_PORT(port), 0)
	if connection == nil do return ""
	defer win.WinHttpCloseHandle(connection)
	request := win.WinHttpOpenRequest(connection, win.utf8_to_wstring("GET"), win.utf8_to_wstring(path), nil, nil, nil, 0)
	if request == nil do return ""
	defer win.WinHttpCloseHandle(request)
	if !win.WinHttpSendRequest(request, nil, 0, nil, 0, 0, 0) do return ""
	if !win.WinHttpReceiveResponse(request, nil) do return ""

	page := make([dynamic]u8, context.temp_allocator)
	chunk: [4096]u8
	for len(page) < 64 * 1024 {
		n: win.DWORD
		if !win.WinHttpReadData(request, &chunk, size_of(chunk), &n) || n == 0 do break
		append(&page, ..chunk[:n])
	}
	return string(page[:])
}

pair :: proc(job: ^Job) {
	ip := text_of(&job.ip)
	s, ok := socket_open(ip, "/", (PAIR_TIME + 5) * 1000)
	if !ok {
		report(job, .Idle, "Could not reach that TV. Is it on?")
		return
	}
	defer socket_close(&s)

	if !socket_send(&s, PAIR_REQUEST) {
		report(job, .Idle, "The TV closed the connection. Is it on?")
		return
	}
	asked := false
	for {
		message, received := receive_json(&s)
		if job_cancelled(job) do return
		if !received {
			report(job, .Idle, asked ? "The message on the TV was not accepted in time" : "The TV closed the connection. Is it on?")
			return
		}
		switch field_string(message, "type") {
		case "registered":
			key := field_string(field(message, "payload"), "client-key")
			if key == "" || len(key) > len(Text{}.data) {
				report(job, .Idle, "The TV did not send a usable key")
				return
			}
			name := text_of(&job.name)
			if name == "" {
				info, _, _ := request(&s, "system/getSystemInfo", "{}")
				name = clean_name(field_string(info, "modelName"))
				if name == "" do name = NO_NAME
			}
			mac := mac_address(ip)
			sync.mutex_lock(&finder_mutex)
			defer sync.mutex_unlock(&finder_mutex)
			if finder.job != job.id do return
			finder.paired = {to_text(name), job.ip, to_text(mac), to_text(key)}
			finder.state = .Paired
			finder.message = {}
			return
		case "error":
			report(job, .Idle, fmt.tprintf("The TV said: %s", field_string(message, "error")))
			return
		case "response":
			asked = true
			report(job, .Pairing, "Now accept the message on the TV")
		}
	}
}
