package main

// The TV menu: choose, rename, remove, find and pair TVs.

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import rl "vendor:raylib"

ROW :: 48

Field :: struct {
	text: [dynamic]rune,
}

focus: ^Field // the text box being typed in, if any
name_field: Field
address_field: Field

menu_open: bool
renaming := -1 // which saved TV is being renamed
removing := -1 // which one is waiting for the second click
removing_until: f64
pairing_until: f64 // when to stop waiting for an answer on the TV
menu_note: string // a fixed text, shown when the finder has nothing to say

current_tv :: proc() -> TV {
	return current < len(tvs) ? tvs[current] : TV{}
}

field_text :: proc(f: ^Field) -> string {
	return utf8.runes_to_string(f.text[:], context.temp_allocator)
}

set_field :: proc(f: ^Field, text: string) {
	clear(&f.text)
	for r in text do append(&f.text, r)
}

// A text box. Returns true when Enter is pressed in it.
text_box :: proc(f: ^Field, box: rl.Rectangle, placeholder: string, max_length: int) -> (entered: bool) {
	if rl.IsMouseButtonPressed(.LEFT) {
		if rl.CheckCollisionPointRec(rl.GetMousePosition(), box) {
			focus = f
		} else if focus == f {
			focus = nil
		}
	}
	typing := focus == f
	if typing {
		for r := rl.GetCharPressed(); r != 0; r = rl.GetCharPressed() {
			if r >= 32 && len(f.text) < max_length do append(&f.text, r)
		}
		if (rl.IsKeyPressed(.BACKSPACE) || rl.IsKeyPressedRepeat(.BACKSPACE)) && len(f.text) > 0 do pop(&f.text)
		entered = rl.IsKeyPressed(.ENTER) || rl.IsKeyPressed(.KP_ENTER)
	}

	rl.DrawRectangleRounded(box, 0.2, 8, PANEL)
	if typing do rl.DrawRectangleRoundedLinesEx(box, 0.2, 8, 2, ACCENT)
	text := field_text(f)
	y := box.y + (box.height - 20) / 2
	rl.BeginScissorMode(i32(box.x) + 8, i32(box.y), i32(box.width) - 16, i32(box.height))
	if len(text) == 0 && !typing {
		draw_text(placeholder, box.x + 10, y, 19, MUTED_TEXT)
	} else {
		shift := max(0, text_width(text, 19) - (box.width - 26))
		draw_text(typing ? fmt.tprintf("%s|", text) : text, box.x + 10 - shift, y, 19)
	}
	rl.EndScissorMode()
	return
}

// Shortens text with "..." until it fits.
fit_text :: proc(text: string, size, width: f32) -> string {
	if text_width(text, size) <= width do return text
	runes := utf8.string_to_runes(text, context.temp_allocator)
	for n := len(runes) - 1; n > 0; n -= 1 {
		short := fmt.tprintf("%s...", utf8.runes_to_string(runes[:n], context.temp_allocator))
		if text_width(short, size) <= width do return short
	}
	return ""
}

// A small TV whose screen has the given color.
draw_tv_icon :: proc(x, y: f32, screen: rl.Color) {
	rl.DrawRectangleRounded({x, y, 34, 23}, 0.25, 6, TEXT)
	rl.DrawRectangleRec({x + 3, y + 3, 28, 17}, screen)
	rl.DrawRectangleRec({x + 15, y + 23, 4, 3}, TEXT)
	rl.DrawRectangleRounded({x + 8, y + 26, 18, 3}, 1, 4, TEXT)
}

// The same TV as the icon of the window and its taskbar button.
set_window_icon :: proc() {
	image := rl.GenImageColor(64, 64, rl.BLANK)
	rl.ImageDrawRectangle(&image, 2, 9, 60, 41, TEXT)
	rl.ImageDrawRectangle(&image, 7, 14, 50, 31, ACCENT)
	rl.ImageDrawRectangle(&image, 28, 50, 8, 5, TEXT)
	rl.ImageDrawRectangle(&image, 16, 55, 32, 4, TEXT)
	rl.SetWindowIcon(image)
	rl.UnloadImage(image)
}

save_or_warn :: proc() {
	menu_note = save_tvs() ? "" : "Could not save the TV settings"
}

open_menu :: proc() {
	menu_open = true
	focus = nil
	renaming, removing = -1, -1
	menu_note = ""
}

close_menu :: proc() {
	menu_open = false
	focus = nil
	stop_finder()
}

choose_tv :: proc(i: int) {
	current = i
	save_or_warn()
	select_tv(current_tv())
}

start_renaming :: proc(i: int) {
	renaming = i
	set_field(&name_field, tvs[i].name)
	focus = &name_field
}

finish_renaming :: proc() {
	name := clean_name(field_text(&name_field))
	if name != "" && name != tvs[renaming].name {
		set_string(&tvs[renaming].name, name)
		save_or_warn()
	}
	renaming = -1
	focus = nil
}

remove_tv :: proc(i: int) {
	free_tv(tvs[i])
	ordered_remove(&tvs, i)
	removing, renaming = -1, -1
	focus = nil
	was_current := i == current
	if i < current do current -= 1
	if was_current do current = 0
	save_or_warn()
	if was_current do select_tv(current_tv())
}

pair_with :: proc(ip, name, mac: string) {
	if len(tvs) >= MAX_TVS && find_saved(ip, mac) < 0 {
		menu_note = "Remove a TV first: the list is full"
		return
	}
	menu_note = ""
	renaming = -1
	focus = nil
	pairing_until = rl.GetTime() + PAIR_TIME
	start_pairing(ip, name)
}

// Takes in what the search and pairing threads found. Runs every frame.
update_finder :: proc(f: ^Finder) {
	// A saved TV that got a new address from the router is still the same TV.
	for i in 0 ..< f.count {
		mac, ip := text_of(&f.found[i].mac), text_of(&f.found[i].ip)
		if mac == "" do continue
		saved := find_saved(ip, mac)
		if saved < 0 do continue
		if own_name := text_of(&f.found[i].name); tvs[saved].name == NO_NAME && own_name != NO_NAME {
			set_string(&tvs[saved].name, own_name)
			save_or_warn()
		}
		if tvs[saved].ip == ip do continue
		set_string(&tvs[saved].ip, ip)
		save_or_warn()
		if saved == current do select_tv(current_tv())
	}

	if f.state == .Pairing && rl.GetTime() > pairing_until do stop_finder("The message on the TV was not accepted in time")
	if f.state != .Paired do return
	stop_finder()
	name, ip, mac, key := text_of(&f.paired.name), text_of(&f.paired.ip), text_of(&f.paired.mac), text_of(&f.paired.key)
	i := find_saved(ip, mac)
	if i >= 0 {
		set_string(&tvs[i].ip, ip)
		if mac != "" do set_string(&tvs[i].mac, mac)
		set_string(&tvs[i].clientKey, key)
	} else {
		i = len(tvs)
		append(&tvs, clone_tv({name, ip, mac, key}))
	}
	clear(&address_field.text)
	choose_tv(i)
	start_renaming(i) // so it can be given a name straight away
}

draw_menu :: proc(f: ^Finder) {
	pairing := f.state == .Pairing
	if rl.GetTime() > removing_until do removing = -1

	if rl.IsKeyPressed(.ESCAPE) {
		if focus != nil {
			focus = nil
			renaming = -1
		} else if len(tvs) > 0 {
			close_menu()
			return
		}
	}

	y: f32 = 92
	section(len(tvs) > 0 ? "Your TVs" : "No TV yet. Turn yours on, then find it here.", y)
	y += 24
	for i := 0; i < len(tvs); i += 1 {
		if i == renaming {
			save := text_box(&name_field, {MARGIN, y, 270, 42}, "Name", MAX_NAME)
			if button(300, y, 80, 42, "Save", ACCENT) || save do finish_renaming()
		} else {
			if button(MARGIN, y, 184, 42, "", i == current ? ACCENT : PANEL) && !pairing {
				if i != current do choose_tv(i)
				close_menu()
				return
			}
			draw_text(fit_text(tvs[i].name, 18, 164), MARGIN + 10, y + 4, 18)
			draw_text(tvs[i].ip, MARGIN + 10, y + 24, 13, i == current ? TEXT : MUTED_TEXT)
			if button(212, y, 80, 42, "Rename") do start_renaming(i)
			if button(300, y, 80, 42, i == removing ? "Sure?" : "Remove", i == removing ? DANGER : PANEL) && !pairing {
				if i == removing {
					remove_tv(i)
					return
				}
				removing = i
				removing_until = rl.GetTime() + 3
			}
		}
		y += ROW
	}

	y += 10
	if pairing {
		if button(MARGIN, y, 360, 42, "Cancel") do stop_finder("Cancelled")
	} else if f.state == .Searching {
		button(MARGIN, y, 360, 42, "Searching...")
	} else if button(MARGIN, y, 360, 42, "Find my TV", ACCENT) {
		menu_note = ""
		start_search()
	}
	y += ROW

	note := text_of(&f.message)
	if note == "" || menu_note != "" do note = menu_note
	if note != "" && f.state != .Searching {
		draw_text(fit_text(note, 16, 360), MARGIN, y + 2, 16, pairing ? TEXT : MUTED_TEXT)
	}
	y += 28
	if pairing do return

	for i in 0 ..< f.count {
		name, ip, mac := text_of(&f.found[i].name), text_of(&f.found[i].ip), text_of(&f.found[i].mac)
		saved := find_saved(ip, mac)
		draw_text(fit_text(saved >= 0 ? tvs[saved].name : name, 18, 230), MARGIN + 10, y + 2, 18)
		draw_text(saved >= 0 ? fmt.tprintf("%s - already saved", ip) : ip, MARGIN + 10, y + 23, 13, MUTED_TEXT)
		if button(270, y, 110, 42, saved >= 0 ? "Pair again" : "Pair", saved >= 0 ? PANEL : ACCENT) do pair_with(ip, name, mac)
		y += ROW
	}

	section("Not found? Type the TV's address", y + 4)
	y += 26
	entered := text_box(&address_field, {MARGIN, y, 240, 42}, "For example 192.168.1.50", 15)
	if button(270, y, 110, 42, "Pair") || entered {
		ip := strings.trim_space(field_text(&address_field))
		if _, ok := parse_ip(ip); ok {
			pair_with(ip, "", "")
		} else {
			stop_finder()
			menu_note = "That is not an address like 192.168.1.50"
		}
	}
}
