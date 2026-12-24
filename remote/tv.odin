package main

// Talks to the TV on a background thread, so the window never freezes.
// Uses Windows' own WinHTTP for the secure WebSocket connection.

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:sync"
import win "core:sys/windows"
import "core:time"

foreign import winhttp_ws "system:Winhttp.lib"

@(default_calling_convention = "system")
foreign winhttp_ws {
	WinHttpSetOption :: proc(h: win.HINTERNET, option: win.DWORD, buffer: rawptr, length: win.DWORD) -> win.BOOL ---
	WinHttpSetTimeouts :: proc(h: win.HINTERNET, resolve, connect, send, receive: i32) -> win.BOOL ---
	WinHttpWebSocketCompleteUpgrade :: proc(request: win.HINTERNET, ctx: uintptr) -> win.HINTERNET ---
	WinHttpWebSocketSend :: proc(ws: win.HINTERNET, buffer_type: i32, buffer: rawptr, length: win.DWORD) -> win.DWORD ---
	WinHttpWebSocketReceive :: proc(ws: win.HINTERNET, buffer: rawptr, length: win.DWORD, read: ^win.DWORD, buffer_type: ^i32) -> win.DWORD ---
}

OPTION_SECURITY_FLAGS :: 31
OPTION_UPGRADE_TO_WEB_SOCKET :: 114
IGNORE_CERT_ERRORS :: 0x3300 // the TV uses a self-signed certificate
WS_UTF8_MESSAGE :: 2
WS_UTF8_FRAGMENT :: 3
WS_CLOSE :: 4

TV_PORT :: 3001
WAKE_PORT :: 9
WAKE_WAIT :: 20 * time.Second // how long to show "Turning on..."


Command_Kind :: enum {
	Request,
	Button,
	Power_Off,
	Wake,
	Select, // switch to another TV
}

Power :: enum {
	Unknown,
	On,
	Off,
	Turning_On,
}

Command :: struct {
	kind:    Command_Kind,
	target:  string, // address for Request, button name for Button
	payload: string,
	tv:      TV, // for Select
	turn:    int,
}

// What the window shows. Plain data, so it can be copied under the lock.
View :: struct {
	connected:     bool,
	power:         Power,
	pointer_ready: bool,
	muted:         bool,
	volume:        int,
	status:        [120]u8,
	status_len:    int,
	app:           [64]u8,
	app_len:       int,
}

Shared :: struct {
	mutex: sync.Mutex,
	cond:  sync.Cond,
	queue: [dynamic]Command,
	view:  View,
	turn:  int, // goes up when another TV is chosen
}

shared: Shared
config: TV // the TV in use; belongs to the background thread
selftest: bool
wake_until: time.Tick // only used by the background thread, like the next two
worker_turn: int // out of date while the thread still works with the previous TV
needs_pairing: bool // stops it from asking the TV again and again

Socket :: struct {
	session, connection, handle: win.HINTERNET,
}

// ---- called from the window thread ----

push :: proc(kind: Command_Kind, target: string, payload := "{}") {
	sync.mutex_lock(&shared.mutex)
	if len(shared.queue) < 32 {
		append(&shared.queue, Command{kind = kind, target = strings.clone(target), payload = strings.clone(payload)})
	}
	sync.mutex_unlock(&shared.mutex)
	sync.cond_signal(&shared.cond)
}

// Switches to a TV, or to none at all. Commands meant for the last one are dropped.
select_tv :: proc(tv: TV) {
	sync.mutex_lock(&shared.mutex)
	for c in shared.queue do free_command(c)
	clear(&shared.queue)
	shared.turn += 1
	shared.view = {}
	shared.view.status_len = copy(shared.view.status[:], tv.ip == "" ? "Not set up yet" : "Connecting...")
	append(&shared.queue, Command{kind = .Select, tv = clone_tv(tv), turn = shared.turn})
	sync.mutex_unlock(&shared.mutex)
	sync.cond_signal(&shared.cond)
}

free_command :: proc(c: Command) {
	delete(c.target)
	delete(c.payload)
	free_tv(c.tv)
}

get_view :: proc() -> View {
	sync.mutex_lock(&shared.mutex)
	defer sync.mutex_unlock(&shared.mutex)
	return shared.view
}

// ---- background thread ----

waking :: proc() -> bool {
	return time.tick_diff(time.tick_now(), wake_until) > 0
}

set_status :: proc(connected: bool, text: string, power: Power) {
	power := power
	if power == .Off && waking() do power = .Turning_On
	sync.mutex_lock(&shared.mutex)
	defer sync.mutex_unlock(&shared.mutex)
	if worker_turn != shared.turn do return
	shared.view.connected = connected
	shared.view.power = power
	shared.view.status_len = copy(shared.view.status[:], text)
}

hex_digit :: proc(c: u8) -> (value: u8, ok: bool) {
	switch c {
	case '0' ..= '9': return c - '0', true
	case 'a' ..= 'f': return c - 'a' + 10, true
	case 'A' ..= 'F': return c - 'A' + 10, true
	}
	return 0, false
}

// Accepts AA-BB-CC-DD-EE-FF or AA:BB:CC:DD:EE:FF.
parse_mac :: proc(text: string) -> (mac: [6]u8, ok: bool) {
	digits := 0
	for i in 0 ..< len(text) {
		if text[i] == '-' || text[i] == ':' do continue
		value := hex_digit(text[i]) or_return
		if digits >= 12 do return
		mac[digits / 2] = mac[digits / 2] << 4 | value
		digits += 1
	}
	return mac, digits == 12
}

parse_ip :: proc(text: string) -> (ip: [4]u8, ok: bool) {
	part, value, digits := 0, 0, 0
	for i in 0 ..= len(text) {
		if i == len(text) || text[i] == '.' {
			if digits == 0 || part > 3 do return
			ip[part] = u8(value)
			part += 1
			value, digits = 0, 0
			continue
		}
		if text[i] < '0' || text[i] > '9' do return
		value = value * 10 + int(text[i] - '0')
		digits += 1
		if value > 255 do return
	}
	return ip, part == 4
}

// Turns the TV on: a "magic packet" with its hardware address, sent to the
// whole home network (assumes the usual 255.255.255.0 network).
send_wake :: proc() -> bool {
	mac, mac_ok := parse_mac(config.mac)
	ip, ip_ok := parse_ip(config.ip)
	if !mac_ok || !ip_ok do return false

	packet: [102]u8
	for i in 0 ..< 6 do packet[i] = 0xff
	for i in 6 ..< len(packet) do packet[i] = mac[(i - 6) % 6]

	data: win.WSADATA
	if win.WSAStartup(0x0202, &data) != 0 do return false
	defer win.WSACleanup()
	s := win.socket(win.AF_INET, win.SOCK_DGRAM, 0)
	if s == win.INVALID_SOCKET do return false
	defer win.closesocket(s)
	broadcast: i32 = 1
	if win.setsockopt(s, win.SOL_SOCKET, win.SO_BROADCAST, &broadcast, size_of(broadcast)) != 0 do return false

	address: win.sockaddr_in
	address.sin_family = u16(win.AF_INET)
	address.sin_port = WAKE_PORT
	ip[3] = 255
	address.sin_addr.s_addr = transmute(u32)ip
	sent := false
	for _ in 0 ..< 3 {
		n := win.sendto(s, &packet, len(packet), 0, cast(^win.SOCKADDR_STORAGE_LH)&address, size_of(address))
		if n == len(packet) do sent = true
	}
	return sent
}

socket_close :: proc(s: ^Socket) {
	if s.handle != nil do win.WinHttpCloseHandle(s.handle)
	if s.connection != nil do win.WinHttpCloseHandle(s.connection)
	if s.session != nil do win.WinHttpCloseHandle(s.session)
	s^ = {}
}

socket_open :: proc(host: string, path: string, receive_timeout: i32 = 8000) -> (s: Socket, ok: bool) {
	defer if !ok do socket_close(&s)

	s.session = win.WinHttpOpen(nil, win.WINHTTP_ACCESS_TYPE_NO_PROXY, nil, nil, 0)
	if s.session == nil do return
	WinHttpSetTimeouts(s.session, 4000, 4000, 4000, receive_timeout)
	s.connection = win.WinHttpConnect(s.session, win.utf8_to_wstring(host), TV_PORT, 0)
	if s.connection == nil do return

	request := win.WinHttpOpenRequest(
		s.connection, win.utf8_to_wstring("GET"), win.utf8_to_wstring(path),
		nil, nil, nil, win.WINHTTP_FLAG_SECURE,
	)
	if request == nil do return
	defer win.WinHttpCloseHandle(request)

	flags: win.DWORD = IGNORE_CERT_ERRORS
	if !WinHttpSetOption(request, OPTION_SECURITY_FLAGS, &flags, size_of(flags)) do return
	if !WinHttpSetOption(request, OPTION_UPGRADE_TO_WEB_SOCKET, nil, 0) do return
	if !win.WinHttpSendRequest(request, nil, 0, nil, 0, 0, 0) do return
	if !win.WinHttpReceiveResponse(request, nil) do return
	s.handle = WinHttpWebSocketCompleteUpgrade(request, 0)
	ok = s.handle != nil
	return
}

socket_send :: proc(s: ^Socket, text: string) -> bool {
	return WinHttpWebSocketSend(s.handle, WS_UTF8_MESSAGE, raw_data(text), win.DWORD(len(text))) == 0
}

// Reads one whole message, using temporary memory.
socket_receive :: proc(s: ^Socket) -> (text: string, ok: bool) {
	data := make([dynamic]u8, context.temp_allocator)
	chunk: [8192]u8
	for {
		n: win.DWORD
		kind: i32
		if WinHttpWebSocketReceive(s.handle, &chunk, size_of(chunk), &n, &kind) != 0 do return
		if kind == WS_CLOSE do return
		append(&data, ..chunk[:n])
		if len(data) > 4 * 1024 * 1024 do return
		if kind != WS_UTF8_FRAGMENT && kind != 1 do break
	}
	return string(data[:]), true
}

field :: proc(v: json.Value, key: string) -> json.Value {
	object, is_object := v.(json.Object)
	if !is_object do return nil
	return object[key]
}

field_string :: proc(v: json.Value, key: string) -> string {
	s, _ := field(v, key).(json.String)
	return string(s)
}

receive_json :: proc(s: ^Socket) -> (value: json.Value, ok: bool) {
	text := socket_receive(s) or_return
	parsed, err := json.parse_string(text, allocator = context.temp_allocator)
	return parsed, err == nil
}

connect :: proc(s: ^Socket) -> bool {
	opened, ok := socket_open(config.ip, "/")
	if !ok {
		set_status(false, "TV off or not reachable", .Off)
		return false
	}
	s^ = opened

	key, _ := json.marshal(config.clientKey, allocator = context.temp_allocator)
	hello := fmt.tprintf(`{{"type":"register","id":"reg","payload":{{"client-key":%s}}}}`, string(key))
	if socket_send(s, hello) {
		for {
			message, received := receive_json(s)
			if !received do break
			if field_string(message, "type") == "registered" {
				set_status(true, "Connected", .On)
				return true
			}
			if field_string(message, "type") == "error" || field_string(field(message, "payload"), "pairingType") != "" {
				socket_close(s)
				needs_pairing = true
				set_status(false, "Needs pairing: click here", .Unknown)
				return false
			}
		}
	}
	socket_close(s)
	// In standby the TV accepts the connection, then closes it.
	set_status(false, "Not connected - TV off", .Off)
	return false
}

next_id: int

// alive=false means the connection broke; error is the TV refusing the command.
request :: proc(s: ^Socket, uri, payload: string) -> (reply: json.Value, error: string, alive: bool) {
	next_id += 1
	id := fmt.tprintf("r%d", next_id)
	message := fmt.tprintf(`{{"type":"request","id":"%s","uri":"ssap://%s","payload":%s}}`, id, uri, payload)
	if !socket_send(s, message) do return
	for {
		m, ok := receive_json(s)
		if !ok do return
		if field_string(m, "id") != id do continue
		if field_string(m, "type") == "error" do return nil, field_string(m, "error"), true
		reply = field(m, "payload")
		if done, is_bool := field(reply, "returnValue").(json.Boolean); is_bool && !bool(done) {
			error = field_string(reply, "errorText")
			if error == "" do error = "the TV refused"
		}
		return reply, error, true
	}
}

// Remote-control buttons travel over a second connection that the TV hands out.
pointer_open :: proc(main_socket, pointer: ^Socket) -> (error: string, alive: bool) {
	if pointer.handle != nil do return "", true
	reply, err, ok := request(main_socket, "com.webos.service.networkinput/getPointerInputSocket", "{}")
	if !ok || err != "" do return err, ok
	url := field_string(reply, "socketPath")
	// Only the path is used, so the connection always goes to the paired TV.
	scheme := strings.index(url, "://")
	if scheme < 0 do return "no button connection offered", true
	rest := url[scheme + 3:]
	slash := strings.index_byte(rest, '/')
	if slash < 0 do return "no button connection offered", true
	opened, opened_ok := socket_open(config.ip, rest[slash:])
	if !opened_ok do return "button connection failed", true
	pointer^ = opened
	return "", true
}

press :: proc(main_socket, pointer: ^Socket, button: string) -> (error: string, alive: bool) {
	message := fmt.tprintf("type:button\nname:%s\n\n", button)
	for _ in 0 ..< 2 {
		error, alive = pointer_open(main_socket, pointer)
		if !alive || error != "" do return
		if socket_send(pointer, message) do return "", true
		socket_close(pointer)
	}
	return "button connection failed", true
}

refresh :: proc(s: ^Socket) -> bool {
	state, perr, pok := request(s, "com.webos.service.tvpower/power/getPowerState", "{}")
	if !pok do return false
	power := Power.On // it answers, so it is on unless it says otherwise
	if perr == "" {
		switch field_string(state, "state") {
		case "Active Standby", "Suspend", "Power Off":
			power = .Off
		}
	}
	if power == .On do wake_until = {}
	if power == .Off && waking() do power = .Turning_On

	volume, verr, vok := request(s, "audio/getVolume", "{}")
	if !vok do return false
	app, aerr, aok := request(s, "com.webos.applicationManager/getForegroundAppInfo", "{}")
	if !aok do return false

	sync.mutex_lock(&shared.mutex)
	defer sync.mutex_unlock(&shared.mutex)
	if worker_turn != shared.turn do return true
	shared.view.power = power
	if verr == "" {
		levels := field(volume, "volumeStatus")
		if levels == nil do levels = volume
		if n, is_number := field(levels, "volume").(json.Float); is_number do shared.view.volume = int(n)
		mute, has_mute := field(levels, "muteStatus").(json.Boolean)
		if !has_mute do mute, _ = field(levels, "muted").(json.Boolean)
		shared.view.muted = bool(mute)
	}
	if aerr == "" do shared.view.app_len = copy(shared.view.app[:], app_name(field_string(app, "appId")))
	return true
}

run_command :: proc(s, pointer: ^Socket, c: Command) -> bool {
	error: string
	alive: bool
	switch c.kind {
	case .Button:
		error, alive = press(s, pointer, c.target)
	case .Wake, .Select: // handled by the worker, which needs no connection for them
		return true
	case .Request, .Power_Off:
		_, error, alive = request(s, c.target, c.payload)
	}
	if !alive do return false
	set_status(true, error == "" ? "Connected" : fmt.tprintf("TV said: %s", error), get_view().power)
	return true
}

worker :: proc() {
	// Without the C runtime the default temporary memory is shared between
	// threads, so this thread needs its own.
	temp: runtime.Default_Temp_Allocator
	runtime.default_temp_allocator_init(&temp, 1024 * 1024, context.allocator)
	context.temp_allocator = runtime.default_temp_allocator(&temp)

	s, pointer: Socket
	first := true
	for {
		free_all(context.temp_allocator)

		command: Command
		has_command := false
		sync.mutex_lock(&shared.mutex)
		if len(shared.queue) == 0 && !first {
			sync.cond_wait_with_timeout(&shared.cond, &shared.mutex, waking() ? time.Second : 3 * time.Second)
		}
		if len(shared.queue) > 0 {
			command = shared.queue[0]
			ordered_remove(&shared.queue, 0)
			has_command = true
		}
		more := len(shared.queue) > 0
		sync.mutex_unlock(&shared.mutex)
		first = false

		if has_command && command.kind == .Select {
			has_command = false
			socket_close(&s)
			socket_close(&pointer)
			free_tv(config)
			config = command.tv
			worker_turn = command.turn
			wake_until = {}
			needs_pairing = false
		}
		if config.ip == "" || needs_pairing {
			if has_command do free_command(command)
			continue
		}

		if has_command && command.kind == .Wake {
			free_command(command)
			has_command = false
			// Any connection from before standby is stale.
			socket_close(&s)
			socket_close(&pointer)
			if !send_wake() {
				set_status(false, "Could not send the wake signal", .Off)
				continue
			}
			wake_until = time.tick_add(time.tick_now(), WAKE_WAIT)
			set_status(false, "Turning on...", .Turning_On)
		}

		if s.handle == nil && !connect(&s) {
			if has_command do free_command(command)
			continue
		}

		alive := true
		if has_command {
			alive = run_command(&s, &pointer, command)
			if !alive && command.kind == .Power_Off {
				set_status(false, "Not connected - TV off", .Off)
			} else if !alive {
				// The connection had gone stale: reconnect and try once more.
				socket_close(&s)
				socket_close(&pointer)
				if connect(&s) do alive = run_command(&s, &pointer, command)
			}
			free_command(command)
		}

		if alive && !more do alive = refresh(&s)
		if alive && selftest && pointer.handle == nil {
			error, _ := pointer_open(&s, &pointer) // connects, presses nothing
			sync.mutex_lock(&shared.mutex)
			if worker_turn == shared.turn do shared.view.pointer_ready = error == "" && pointer.handle != nil
			sync.mutex_unlock(&shared.mutex)
		}
		if !alive {
			socket_close(&s)
			socket_close(&pointer)
			if !has_command || command.kind != .Power_Off do set_status(false, "Connection lost, retrying", .Unknown)
		}
	}
}
