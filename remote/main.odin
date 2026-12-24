package main

// The remote-control window. Run with "--selftest picture.png" to connect,
// save a picture of the window and exit without pressing anything on the TV.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:thread"
import rl "vendor:raylib"

WIDTH :: 400
HEIGHT :: 790
MARGIN :: 20

BACKGROUND :: rl.Color{22, 24, 29, 255}
PANEL :: rl.Color{42, 46, 55, 255}
ACCENT :: rl.Color{70, 110, 220, 255}
DANGER :: rl.Color{190, 55, 60, 255}
TEXT :: rl.Color{235, 237, 242, 255}
MUTED_TEXT :: rl.Color{160, 166, 178, 255}

App :: struct {
	name, id: string,
}

SHORTCUTS := [?]App {
	{"YouTube", "youtube.leanback.v4"},
	{"Netflix", "netflix"},
	{"Plex", "cdp-30"},
	{"Disney+", "com.disney.disneyplus-prod"},
	{"HBO Max", "com.wbd.stream"},
	{"Prime Video", "amazon"},
}

font: rl.Font

app_name :: proc(id: string) -> string {
	for app in SHORTCUTS do if app.id == id do return app.name
	switch id {
	case "":
		return "Nothing open"
	case "com.webos.app.home":
		return "Home"
	case "com.webos.app.discovery":
		return "App store"
	case "com.webos.app.livetv":
		return "Live TV"
	}
	return id
}

draw_text :: proc(text: string, x, y, size: f32, color := TEXT) {
	rl.DrawTextEx(font, strings.clone_to_cstring(text, context.temp_allocator), {x, y}, size, 0, color)
}

text_width :: proc(text: string, size: f32) -> f32 {
	return rl.MeasureTextEx(font, strings.clone_to_cstring(text, context.temp_allocator), size, 0).x
}

button :: proc(x, y, w, h: f32, label: string, color := PANEL) -> bool {
	r := rl.Rectangle{x, y, w, h}
	hover := rl.CheckCollisionPointRec(rl.GetMousePosition(), r)
	c := color
	if hover do c = rl.ColorBrightness(color, rl.IsMouseButtonDown(.LEFT) ? -0.15 : 0.12)
	rl.DrawRectangleRounded(r, 0.3, 8, c)
	size: f32 = 19
	draw_text(label, x + (w - text_width(label, size)) / 2, y + (h - size) / 2, size)
	return hover && rl.IsMouseButtonPressed(.LEFT)
}

// A button with a triangle drawn on it, pointing dx,dy.
arrow_button :: proc(x, y, w, h, dx, dy: f32) -> bool {
	clicked := button(x, y, w, h, "")
	c := rl.Vector2{x + w / 2, y + h / 2}
	tip := c + rl.Vector2{dx, dy} * 10
	base := c - rl.Vector2{dx, dy} * 7
	side := rl.Vector2{dy, -dx} * 11
	rl.DrawTriangle(tip, base + side, base - side, TEXT)
	return clicked
}

section :: proc(text: string, y: f32) {
	draw_text(text, MARGIN, y, 15, MUTED_TEXT)
}

draw_remote :: proc(view: ^View, type_field: ^Field) {
	// Arrows and OK
	if arrow_button(160, 86, 80, 56, 0, -1) do push(.Button, "UP")
	if arrow_button(70, 150, 80, 56, -1, 0) do push(.Button, "LEFT")
	if button(160, 150, 80, 56, "OK", ACCENT) do push(.Button, "ENTER")
	if arrow_button(250, 150, 80, 56, 1, 0) do push(.Button, "RIGHT")
	if arrow_button(160, 214, 80, 56, 0, 1) do push(.Button, "DOWN")
	if button(MARGIN, 284, 175, 46, "Back") do push(.Button, "BACK")
	if button(205, 284, 175, 46, "Home") do push(.Button, "HOME")

	// Volume
	section("Volume", 344)
	if button(MARGIN, 366, 80, 46, "-") do push(.Request, "audio/volumeDown")
	level := view.muted ? "Muted" : fmt.tprintf("%d", view.volume)
	if !view.connected do level = "--"
	draw_text(level, 155 - text_width(level, 24) / 2, 377, 24)
	if button(210, 366, 80, 46, "+") do push(.Request, "audio/volumeUp")
	if button(300, 366, 80, 46, view.muted ? "Unmute" : "Mute") {
		push(.Request, "audio/setMute", view.muted ? `{"mute":false}` : `{"mute":true}`)
	}

	// Playback
	section("Playback", 426)
	if button(MARGIN, 448, 113, 46, "Play") do push(.Request, "media.controls/play")
	if button(143, 448, 114, 46, "Pause") do push(.Request, "media.controls/pause")
	if button(267, 448, 113, 46, "Stop") do push(.Request, "media.controls/stop")

	// Inputs
	section("Inputs", 508)
	for i in 0 ..< 4 {
		if button(MARGIN + f32(i) * 92, 530, 84, 42, fmt.tprintf("HDMI %d", i + 1)) {
			push(.Request, "tv/switchInput", fmt.tprintf(`{{"inputId":"HDMI_%d"}}`, i + 1))
		}
	}

	// Apps
	section("Apps", 584)
	for app, i in SHORTCUTS {
		x := MARGIN + f32(i % 3) * 123
		y := 606 + f32(i / 3) * 48
		if button(x, y, 114, 42, app.name) do push(.Request, "system.launcher/launch", fmt.tprintf(`{{"id":"%s"}}`, app.id))
	}

	// Typing into a text box on the TV
	section("Type on the TV (open a search box there first)", 706)
	send := text_box(type_field, {MARGIN, 728, 200, 42}, "Click to type", 200)
	if button(228, 728, 72, 42, "Send", ACCENT) do send = true
	if button(308, 728, 72, 42, "Enter") do push(.Request, "com.webos.service.ime/sendEnterKey")

	if focus != nil {
		if rl.IsKeyPressed(.ESCAPE) do focus = nil
	} else {
		// Keyboard shortcuts when not typing
		if rl.IsKeyPressed(.UP) || rl.IsKeyPressedRepeat(.UP) do push(.Button, "UP")
		if rl.IsKeyPressed(.DOWN) || rl.IsKeyPressedRepeat(.DOWN) do push(.Button, "DOWN")
		if rl.IsKeyPressed(.LEFT) || rl.IsKeyPressedRepeat(.LEFT) do push(.Button, "LEFT")
		if rl.IsKeyPressed(.RIGHT) || rl.IsKeyPressedRepeat(.RIGHT) do push(.Button, "RIGHT")
		if rl.IsKeyPressed(.ENTER) do push(.Button, "ENTER")
		if rl.IsKeyPressed(.BACKSPACE) || rl.IsKeyPressed(.ESCAPE) do push(.Button, "BACK")
		if rl.IsKeyPressed(.HOME) do push(.Button, "HOME")
	}

	if send && len(type_field.text) > 0 {
		Insert :: struct {
			text:    string,
			replace: int,
		}
		payload, err := json.marshal(Insert{field_text(type_field), 0}, allocator = context.temp_allocator)
		if err == nil {
			push(.Request, "com.webos.service.ime/insertText", string(payload))
			clear(&type_field.text)
		}
	}
}

main :: proc() {
	picture: string
	if len(os.args) == 3 && os.args[1] == "--selftest" {
		selftest = true
		picture = os.args[2]
	}

	rl.SetTraceLogLevel(.WARNING)
	rl.SetConfigFlags({.MSAA_4X_HINT, .VSYNC_HINT})
	rl.InitWindow(WIDTH, HEIGHT, "TV Remote")
	rl.SetExitKey(.KEY_NULL)
	rl.SetTargetFPS(60)

	letters: [224]rune
	for &letter, i in letters do letter = rune(32 + i)
	font = rl.LoadFontEx("C:/Windows/Fonts/segoeui.ttf", 38, raw_data(letters[:]), len(letters))
	rl.SetTextureFilter(font.texture, .BILINEAR)

	set_window_icon()
	load_tvs()
	menu_open = len(tvs) == 0
	if settings_broken do menu_note = "The saved TV settings could not be read"
	select_tv(current_tv())
	thread.create_and_start(worker)

	type_field: Field
	confirm_off_until: f64 = 0
	title: string
	for !rl.WindowShouldClose() {
		free_all(context.temp_allocator)
		view := get_view()

		rl.BeginDrawing()
		rl.ClearBackground(BACKGROUND)

		found := get_finder()
		update_finder(&found)

		// The TV in use and how it is doing. Clicking it opens the menu.
		tv := current_tv()
		status := string(view.status[:view.status_len])
		color := view.connected ? rl.GREEN : rl.RED
		#partial switch view.power {
		case .On:
			if status == "Connected" do status = "Connected - TV on"
		case .Off:
			if status == "Connected" do status = "Connected - TV off"
			color = rl.GRAY
		case .Turning_On:
			status = "Turning on..."
			color = rl.ORANGE
		}
		if tv.ip == "" do color = rl.GRAY
		name := tv.ip == "" ? "No TV yet" : tv.name
		if button(MARGIN, 16, 270, 50, "") {
			if !menu_open {
				open_menu()
				if strings.has_prefix(status, "Needs pairing") do menu_note = "Click Find my TV, then Pair again"
			} else if len(tvs) > 0 {
				close_menu()
			}
		}
		draw_tv_icon(MARGIN + 12, 27, color)
		draw_text(fit_text(name, 19, 176), MARGIN + 58, 21, 19)
		draw_text(fit_text(status, 15, 176), MARGIN + 58, 43, 15, MUTED_TEXT)
		tip: f32 = menu_open ? -1 : 1
		middle := rl.Vector2{MARGIN + 250, 41}
		rl.DrawTriangle(middle + {0, 4 * tip}, middle + {7 * tip, -4 * tip}, middle + {-7 * tip, -4 * tip}, MUTED_TEXT)
		if !menu_open && view.connected && view.power == .On {
			draw_text(fmt.tprintf("On screen: %s", string(view.app[:view.app_len])), MARGIN, 68, 14, MUTED_TEXT)
		}

		// The same in the title bar
		new_title := tv.ip == "" ? "TV Remote" : fmt.tprintf("%s - %s", name, status)
		if new_title != title {
			delete(title)
			title = strings.clone(new_title)
			rl.SetWindowTitle(strings.clone_to_cstring(title, context.temp_allocator))
		}

		// Power: turns the TV on when it is off, and off when it is on.
		// Turning off needs a second click to confirm.
		if view.power != .On do confirm_off_until = 0
		confirming := rl.GetTime() < confirm_off_until
		if view.power == .Off {
			if button(300, 16, 80, 50, "On", ACCENT) do push(.Wake, "")
		} else if tv.ip == "" {
			// nothing to turn on or off yet
		} else if view.power != .On {
			button(300, 16, 80, 50, "...") // not known yet, so it does nothing
		} else if button(300, 16, 80, 50, confirming ? "Sure?" : "Off", confirming ? DANGER : PANEL) {
			if confirming {
				push(.Power_Off, "system/turnOff")
				confirm_off_until = 0
			} else {
				confirm_off_until = rl.GetTime() + 3
			}
		}

		if menu_open {
			draw_menu(&found)
		} else {
			draw_remote(&view, &type_field)
		}

		done := selftest && (rl.GetTime() > 20 || (view.connected && view.pointer_ready && view.app_len > 0))
		if done {
			rl.EndDrawing()
			image := rl.LoadImageFromScreen()
			saved := rl.ExportImage(image, strings.clone_to_cstring(picture, context.temp_allocator))
			fmt.printfln(
				"power=%v connected=%v buttons=%v volume=%d app=%s status=%s picture=%v",
				view.power, view.connected, view.pointer_ready, view.volume,
				string(view.app[:view.app_len]), string(view.status[:view.status_len]), saved,
			)
			os.exit(view.connected && view.pointer_ready ? 0 : 1)
		}
		rl.EndDrawing()
	}

	rl.CloseWindow()
	// Needed: without the C runtime, returning from main leaves other threads
	// running and the program would never close.
	os.exit(0)
}
