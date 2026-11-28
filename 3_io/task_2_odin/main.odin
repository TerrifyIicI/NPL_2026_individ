package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:strconv"
import "core:slice"
import "core:mem"

// Error types
Editor_Error :: enum {
    None,
    File_Not_Found,
    File_Read_Error,
    File_Write_Error,
    Output_Exists_Or_Unavailable,
    Invalid_Offset,
    Invalid_Length,
    Out_Of_Bounds,
    Invalid_Hex,
    No_File_Opened,
    No_Undo_Available,
}

// Patch represents a single edit operation
Patch :: struct {
    offset: int,
    old_bytes: [dynamic]u8,
    new_bytes: [dynamic]u8,
}

// Editor state
Editor :: struct {
    filename: string,
    file_size: int,
    patches: [dynamic]Patch,
    page_size: int,
    max_view_bytes: int,
}

// Initialize editor
editor_init :: proc() -> Editor {
    return Editor{
        filename = "",
        file_size = 0,
        patches = make([dynamic]Patch),
        page_size = 16,
        max_view_bytes = 4096,
    }
}

// Cleanup editor resources
editor_destroy :: proc(ed: ^Editor) {
    for &patch in ed.patches {
        delete(patch.old_bytes)
        delete(patch.new_bytes)
    }
    delete(ed.patches)
    delete(ed.filename)
}

// Read bytes from file considering patches
read_bytes_with_patches :: proc(ed: ^Editor, offset: int, length: int, allocator := context.allocator) -> ([]u8, Editor_Error) {
    if ed.filename == "" {
        return nil, .No_File_Opened
    }
    if offset < 0 || length < 0 {
        return nil, .Invalid_Offset
    }
    if offset >= ed.file_size {
        return nil, .Out_Of_Bounds
    }

    // Adjust length if it goes beyond file size
    actual_length := length
    if length > ed.file_size - offset {
        actual_length = ed.file_size - offset
    }

    // Read from file
    file, err := os.open(ed.filename, os.O_RDONLY)
    if err != nil {
        return nil, .File_Read_Error
    }
    defer os.close(file)

    buffer := make([]u8, actual_length, allocator)
    _, seek_err := os.seek(file, i64(offset), .Start)
    if seek_err != nil {
        delete(buffer, allocator)
        return nil, .File_Read_Error
    }

    bytes_read, read_err := os.read_full(file, buffer)
    if read_err != nil || bytes_read != actual_length {
        delete(buffer, allocator)
        return nil, .File_Read_Error
    }

    // Apply patches
    for &patch in ed.patches {
        patch_start := patch.offset
        patch_end := patch.offset + len(patch.new_bytes)
        view_start := offset
        view_end := offset + actual_length

        // Check if patch overlaps with view
        if patch_start < view_end && patch_end > view_start {
            overlap_start := max(patch_start, view_start)
            overlap_end := min(patch_end, view_end)

            for i := overlap_start; i < overlap_end; i += 1 {
                buffer_idx := i - view_start
                patch_idx := i - patch_start
                if buffer_idx >= 0 && buffer_idx < len(buffer) && patch_idx >= 0 && patch_idx < len(patch.new_bytes) {
                    buffer[buffer_idx] = patch.new_bytes[patch_idx]
                }
            }
        }
    }

    return buffer, .None
}

// OPEN command
cmd_open :: proc(ed: ^Editor, path: string) -> Editor_Error {
    file, err := os.open(path, os.O_RDONLY)
    if err != nil {
        return .File_Not_Found
    }
    defer os.close(file)

    size, stat_err := os.file_size(file)
    if stat_err != nil {
        return .File_Read_Error
    }

    next_filename := strings.clone(path)
    delete(ed.filename)
    ed.filename = next_filename
    ed.file_size = int(size)

    // Clear existing patches
    for &patch in ed.patches {
        delete(patch.old_bytes)
        delete(patch.new_bytes)
    }
    clear(&ed.patches)

    fmt.printf("Opened: %s (%d bytes)\n", path, ed.file_size)
    return .None
}

// VIEW command - display hex dump
cmd_view :: proc(ed: ^Editor, offset: int, length: int) -> Editor_Error {
    bytes, err := read_bytes_with_patches(ed, offset, min(length, ed.max_view_bytes))
    if err != .None {
        return err
    }
    defer delete(bytes)

    // Print hex dump
    for i := 0; i < len(bytes); i += ed.page_size {
        // Print offset
        fmt.printf("%08x: ", offset + i)

        // Print hex bytes
        chunk_size := min(ed.page_size, len(bytes) - i)
        for j := 0; j < chunk_size; j += 1 {
            fmt.printf("%02x ", bytes[i + j])
            if j == 7 {
                fmt.print(" ")
            }
        }

        // Pad if less than page_size
        for j := chunk_size; j < ed.page_size; j += 1 {
            fmt.print("   ")
            if j == 7 {
                fmt.print(" ")
            }
        }

        // Print ASCII representation
        fmt.print(" |")
        for j := 0; j < chunk_size; j += 1 {
            b := bytes[i + j]
            if b >= 32 && b <= 126 {
                fmt.printf("%c", rune(b))
            } else {
                fmt.print(".")
            }
        }
        // Pad ASCII
        for j := chunk_size; j < ed.page_size; j += 1 {
            fmt.print(" ")
        }
        fmt.print("|\n")
    }

    return .None
}

// Parse hex string to bytes
parse_hex_bytes :: proc(hex_str: string, allocator := context.allocator) -> ([]u8, bool) {
    // Remove spaces and validate
    cleaned, allocated := strings.replace_all(strings.trim_space(hex_str), " ", "")
    defer if allocated { delete(cleaned) }

    if len(cleaned) % 2 != 0 {
        return nil, false
    }

    bytes := make([]u8, len(cleaned) / 2, allocator)

    for i := 0; i < len(cleaned); i += 2 {
        hex_byte := cleaned[i:i+2]
        value, ok := strconv.parse_u64_of_base(hex_byte, 16)
        if !ok {
            delete(bytes, allocator)
            return nil, false
        }
        bytes[i/2] = u8(value)
    }

    return bytes, true
}

// FIND command - search for hex pattern
cmd_find :: proc(ed: ^Editor, hex_pattern: string) -> Editor_Error {
    pattern, ok := parse_hex_bytes(hex_pattern)
    if !ok {
        return .Invalid_Hex
    }
    defer delete(pattern)

    if len(pattern) == 0 {
        return .Invalid_Hex
    }

    found_count := 0
    search_size := max(8192, len(pattern))
    if len(pattern) > ed.file_size {
        fmt.println("Pattern not found")
        return .None
    }

    for offset := 0; offset < ed.file_size; {
        read_len := min(search_size, ed.file_size - offset)
        bytes, err := read_bytes_with_patches(ed, offset, read_len)
        if err != .None {
            return err
        }

        // Search for pattern
        for i := 0; i <= len(bytes) - len(pattern); i += 1 {
            match := true
            for j := 0; j < len(pattern); j += 1 {
                if bytes[i + j] != pattern[j] {
                    match = false
                    break
                }
            }
            if match {
                fmt.printf("Found at offset: 0x%08x (%d)\n", offset + i, offset + i)
                found_count += 1
            }
        }

        delete(bytes)

        // Move forward, but overlap by pattern length to catch patterns at boundaries
        offset += read_len - len(pattern) + 1
        if offset + len(pattern) > ed.file_size {
            break
        }
    }

    if found_count == 0 {
        fmt.println("Pattern not found")
    } else {
        fmt.printf("Total matches: %d\n", found_count)
    }

    return .None
}

// REPLACE command - add a patch
cmd_replace :: proc(ed: ^Editor, offset: int, hex_bytes: string) -> Editor_Error {
    if ed.filename == "" {
        return .No_File_Opened
    }

    new_bytes_data, ok := parse_hex_bytes(hex_bytes)
    if !ok {
        return .Invalid_Hex
    }

    if offset < 0 || offset >= ed.file_size || len(new_bytes_data) > ed.file_size - offset {
        delete(new_bytes_data)
        return .Out_Of_Bounds
    }

    // Read old bytes
    old_bytes_data, err := read_bytes_with_patches(ed, offset, len(new_bytes_data))
    if err != .None {
        delete(new_bytes_data)
        return err
    }

    // Create patch
    patch := Patch{
        offset = offset,
        old_bytes = make([dynamic]u8, len(old_bytes_data)),
        new_bytes = make([dynamic]u8, len(new_bytes_data)),
    }

    copy(patch.old_bytes[:], old_bytes_data)
    copy(patch.new_bytes[:], new_bytes_data)

    delete(old_bytes_data)
    delete(new_bytes_data)

    append(&ed.patches, patch)
    fmt.printf("Replaced %d bytes at offset 0x%08x\n", len(patch.new_bytes), offset)

    return .None
}

// UNDO command - remove last patch
cmd_undo :: proc(ed: ^Editor) -> Editor_Error {
    if len(ed.patches) == 0 {
        return .No_Undo_Available
    }

    last_patch := pop(&ed.patches)
    delete(last_patch.old_bytes)
    delete(last_patch.new_bytes)

    fmt.println("Undo: last change reverted")
    return .None
}

// SAVE command - write modified file
cmd_save :: proc(ed: ^Editor, output_path: string) -> Editor_Error {
    if ed.filename == "" {
        return .No_File_Opened
    }

    // Create temporary file
    temp_path := strings.concatenate({output_path, ".tmp"})
    defer delete(temp_path)

    // Open source file
    src_file, src_err := os.open(ed.filename, os.O_RDONLY)
    if src_err != nil {
        return .File_Read_Error
    }
    defer os.close(src_file)

    // Create destination file
    dst_file, dst_err := os.open(temp_path, os.O_WRONLY | os.O_CREATE | os.O_EXCL)
    if dst_err != nil {
        return .File_Write_Error
    }
    defer if dst_file != nil { os.close(dst_file) }
    defer os.remove(temp_path)

    // Copy with patches applied
    buffer_size :: 8192
    buffer := make([]u8, buffer_size)
    defer delete(buffer)

    offset := 0
    for offset < ed.file_size {
        read_len := min(buffer_size, ed.file_size - offset)

        // Read from source
        _, seek_err := os.seek(src_file, i64(offset), .Start)
        if seek_err != nil {
            os.remove(temp_path)
            return .File_Read_Error
        }

        bytes_read, read_err := os.read_full(src_file, buffer[:read_len])
        if read_err != nil || bytes_read != read_len {
            os.remove(temp_path)
            return .File_Read_Error
        }

        // Apply patches to this chunk
        for &patch in ed.patches {
            patch_start := patch.offset
            patch_end := patch.offset + len(patch.new_bytes)
            chunk_start := offset
            chunk_end := offset + bytes_read

            if patch_start < chunk_end && patch_end > chunk_start {
                overlap_start := max(patch_start, chunk_start)
                overlap_end := min(patch_end, chunk_end)

                for i := overlap_start; i < overlap_end; i += 1 {
                    buffer_idx := i - chunk_start
                    patch_idx := i - patch_start
                    if buffer_idx >= 0 && buffer_idx < bytes_read && patch_idx >= 0 && patch_idx < len(patch.new_bytes) {
                        buffer[buffer_idx] = patch.new_bytes[patch_idx]
                    }
                }
            }
        }

        // Write to destination
        bytes_written, write_err := os.write(dst_file, buffer[:bytes_read])
        if write_err != nil || bytes_written != bytes_read {
            os.remove(temp_path)
            return .File_Write_Error
        }

        offset += bytes_read
    }

    // Publish the copy without replacing the source or any existing file.
    close_err := os.close(dst_file)
    dst_file = nil
    if close_err != nil {
        return .File_Write_Error
    }
    if os.link(temp_path, output_path) != nil {
        return .Output_Exists_Or_Unavailable
    }

    fmt.printf("Saved to: %s\n", output_path)
    return .None
}

// INFO command - show editor state
cmd_info :: proc(ed: ^Editor) {
    if ed.filename == "" {
        fmt.println("No file opened")
        return
    }

    fmt.printf("File: %s\n", ed.filename)
    fmt.printf("Size: %d bytes\n", ed.file_size)
    fmt.printf("Patches: %d\n", len(ed.patches))
    fmt.printf("Page size: %d\n", ed.page_size)
    fmt.printf("Max view bytes: %d\n", ed.max_view_bytes)
}

// Process a single command line
process_command :: proc(ed: ^Editor, line: string) -> bool {
    trimmed := strings.trim_space(line)
    if len(trimmed) == 0 || trimmed[0] == '#' {
        return true  // Continue
    }

    parts := strings.fields(trimmed)
    if len(parts) == 0 {
        return true
    }

    cmd := strings.to_upper(parts[0])

    switch cmd {
    case "OPEN":
        if len(parts) < 2 {
            fmt.println("Error: OPEN requires path argument")
            return true
        }
        err := cmd_open(ed, parts[1])
        if err != .None {
            fmt.printf("Error: %v\n", err)
        }

    case "VIEW":
        if len(parts) < 3 {
            fmt.println("Error: VIEW requires offset and length")
            return true
        }
        offset, ok1 := strconv.parse_int(parts[1])
        length, ok2 := strconv.parse_int(parts[2])
        if !ok1 || !ok2 {
            fmt.println("Error: Invalid offset or length")
            return true
        }
        err := cmd_view(ed, offset, length)
        if err != .None {
            fmt.printf("Error: %v\n", err)
        }

    case "FIND":
        if len(parts) < 2 {
            fmt.println("Error: FIND requires hex pattern")
            return true
        }
        pattern := strings.join(parts[1:], " ")
        err := cmd_find(ed, pattern)
        if err != .None {
            fmt.printf("Error: %v\n", err)
        }

    case "REPLACE":
        if len(parts) < 3 {
            fmt.println("Error: REPLACE requires offset and hex bytes")
            return true
        }
        offset, ok := strconv.parse_int(parts[1])
        if !ok {
            fmt.println("Error: Invalid offset")
            return true
        }
        hex_bytes := strings.join(parts[2:], " ")
        err := cmd_replace(ed, offset, hex_bytes)
        if err != .None {
            fmt.printf("Error: %v\n", err)
        }

    case "UNDO":
        err := cmd_undo(ed)
        if err != .None {
            fmt.printf("Error: %v\n", err)
        }

    case "SAVE":
        if len(parts) < 2 {
            fmt.println("Error: SAVE requires output path")
            return true
        }
        err := cmd_save(ed, parts[1])
        if err != .None {
            fmt.printf("Error: %v\n", err)
        }

    case "INFO":
        cmd_info(ed)

    case "QUIT", "EXIT":
        return false  // Stop processing

    case:
        fmt.printf("Unknown command: %s\n", cmd)
    }

    return true
}

// Process script file
process_script :: proc(ed: ^Editor, script_path: string) -> Editor_Error {
    data, err := os.read_entire_file(script_path, context.allocator)
    if err != nil {
        return .File_Not_Found
    }
    defer delete(data)

    content := string(data)
    lines := strings.split(content, "\n")
    defer delete(lines)

    for line in lines {
        if !process_command(ed, line) {
            break
        }
    }

    return .None
}

// Main function
main :: proc() {
    ed := editor_init()
    defer editor_destroy(&ed)

    // Parse command-line arguments
    args := os.args[1:]

    file_path := ""
    script_path := ""

    for i := 0; i < len(args); i += 1 {
        arg := args[i]

        if arg == "--file" && i + 1 < len(args) {
            file_path = args[i + 1]
            i += 1
        } else if arg == "--script" && i + 1 < len(args) {
            script_path = args[i + 1]
            i += 1
        } else if arg == "--page-size" && i + 1 < len(args) {
            size, ok := strconv.parse_int(args[i + 1])
            if ok {
                ed.page_size = size
            }
            i += 1
        } else if arg == "--max-view-bytes" && i + 1 < len(args) {
            size, ok := strconv.parse_int(args[i + 1])
            if ok {
                ed.max_view_bytes = size
            }
            i += 1
        }
    }

    // Auto-open file if provided
    if file_path != "" {
        err := cmd_open(&ed, file_path)
        if err != .None {
            fmt.printf("Error opening file: %v\n", err)
            os.exit(1)
        }
    }

    // Process script if provided
    if script_path != "" {
        err := process_script(&ed, script_path)
        if err != .None {
            fmt.printf("Error processing script: %v\n", err)
            os.exit(1)
        }
        return
    }

    // Interactive mode
    fmt.println("Hex Editor - Type commands (QUIT to exit)")
    fmt.println("Commands: OPEN, VIEW, FIND, REPLACE, UNDO, SAVE, INFO, QUIT")

    line: [dynamic]byte
    defer delete(line)
    byte_buffer: [1]byte
    for {
        fmt.print("> ")

        clear(&line)
        for {
            n, err := os.read(os.stdin, byte_buffer[:])
            if n == 0 || err != nil || byte_buffer[0] == '\n' {
                if (n == 0 || err != nil) && len(line) == 0 {
                    return
                }
                break
            }
            append(&line, byte_buffer[0])
        }
        if !process_command(&ed, string(line[:])) {
            break
        }
    }
}
