(* $&* ocamlopt -o converter converter.ml *)
(* $&* ./converter ppm2qoi input.ppm output.qoi *)
(* $&* ./converter qoi2ppm input.qoi output.ppm *)

(* Type definitions *)
type pixel = { r: int; g: int; b: int }

type chunk =
  | QOI_OP_RGB of pixel
  | QOI_OP_RUN of int

(* Utility functions for binary I/O *)
module BinaryIO = struct
  let read_file filename =
    let ic = open_in_bin filename in
    let len = in_channel_length ic in
    let bytes = Bytes.create len in
    really_input ic bytes 0 len;
    close_in ic;
    bytes

  let write_file filename bytes =
    let oc = open_out_bin filename in
    output_bytes oc bytes;
    close_out oc

  let get_byte bytes pos = Bytes.get_uint8 bytes pos

  let set_byte bytes pos value = Bytes.set_uint8 bytes pos value

  let get_be32 bytes pos =
    let b0 = get_byte bytes pos in
    let b1 = get_byte bytes (pos + 1) in
    let b2 = get_byte bytes (pos + 2) in
    let b3 = get_byte bytes (pos + 3) in
    (b0 lsl 24) lor (b1 lsl 16) lor (b2 lsl 8) lor b3

  let set_be32 bytes pos value =
    set_byte bytes pos ((value lsr 24) land 0xFF);
    set_byte bytes (pos + 1) ((value lsr 16) land 0xFF);
    set_byte bytes (pos + 2) ((value lsr 8) land 0xFF);
    set_byte bytes (pos + 3) (value land 0xFF)
end

(* PPM module *)
module PPM = struct
  let parse bytes =
    let length = Bytes.length bytes in
    let cursor = ref 0 in
    let is_space = function ' ' | '\t' | '\n' | '\r' -> true | _ -> false in
    let rec skip_layout () =
      if !cursor < length then
        match Bytes.get bytes !cursor with
        | c when is_space c -> incr cursor; skip_layout ()
        | '#' ->
            while !cursor < length && Bytes.get bytes !cursor <> '\n' do
              incr cursor
            done;
            skip_layout ()
        | _ -> ()
    in
    let token () =
      skip_layout ();
      let start = !cursor in
      while !cursor < length && not (is_space (Bytes.get bytes !cursor))
            && Bytes.get bytes !cursor <> '#' do
        incr cursor
      done;
      if !cursor = start then failwith "Incomplete PPM header";
      Bytes.sub_string bytes start (!cursor - start)
    in
    if token () <> "P6" then failwith "Invalid PPM: must start with P6";
    let width = int_of_string (token ()) in
    let height = int_of_string (token ()) in
    if int_of_string (token ()) <> 255 then failwith "Only 255 maxval supported";
    if !cursor >= length || not (is_space (Bytes.get bytes !cursor)) then
      failwith "Invalid PPM: missing raster separator";
    let data_start =
      if Bytes.get bytes !cursor = '\r' && !cursor + 1 < length
         && Bytes.get bytes (!cursor + 1) = '\n' then !cursor + 2
      else !cursor + 1
    in
    if width <= 0 || height <= 0 || width > (length - data_start) / 3 / height then
      failwith "Invalid PPM dimensions or truncated raster";
    let pixels = Array.init height (fun y -> Array.init width (fun x ->
      let pos = data_start + (y * width + x) * 3 in
      let r = BinaryIO.get_byte bytes pos in
      let g = BinaryIO.get_byte bytes (pos + 1) in
      let b = BinaryIO.get_byte bytes (pos + 2) in
      { r; g; b }))
    in
    (width, height, pixels)

  let encode width height pixels =
    let header = Printf.sprintf "P6\n%d %d\n255\n" width height in
    let header_len = String.length header in
    let data_len = width * height * 3 in
    let bytes = Bytes.create (header_len + data_len) in
    Bytes.blit_string header 0 bytes 0 header_len;

    for y = 0 to height - 1 do
      for x = 0 to width - 1 do
        let pixel = pixels.(y).(x) in
        let pos = header_len + (y * width + x) * 3 in
        BinaryIO.set_byte bytes pos pixel.r;
        BinaryIO.set_byte bytes (pos + 1) pixel.g;
        BinaryIO.set_byte bytes (pos + 2) pixel.b
      done
    done;
    bytes
end

(* QOI module *)
module QOI : sig
  val encode : int -> int -> pixel array array -> bytes
  val decode : bytes -> int * int * pixel array array
end = struct
  let magic = "qoif"
  let qoi_op_rgb = 0xfe
  let qoi_op_run = 0xc0
  let end_marker = 0x00000001

  let encode width height pixels =
    (* Estimate size: header + worst case (all RGB ops) + end marker *)
    let max_size = 14 + (width * height * 4) + 8 in
    let buffer = Bytes.create max_size in
    let pos = ref 0 in

    (* Write header *)
    Bytes.blit_string magic 0 buffer 0 4;
    pos := 4;
    BinaryIO.set_be32 buffer !pos width;
    pos := !pos + 4;
    BinaryIO.set_be32 buffer !pos height;
    pos := !pos + 4;
    BinaryIO.set_byte buffer !pos 3; (* channels = RGB *)
    pos := !pos + 1;
    BinaryIO.set_byte buffer !pos 0; (* colorspace = sRGB *)
    pos := !pos + 1;

    (* Encode pixels using pattern matching *)
    let prev_pixel = ref None in
    let run_length = ref 0 in

    let flush_run () =
      if !run_length > 0 then begin
        BinaryIO.set_byte buffer !pos (qoi_op_run lor (!run_length - 1));
        pos := !pos + 1;
        run_length := 0
      end
    in

    let encode_pixel pixel =
      match !prev_pixel with
      | Some p when p.r = pixel.r && p.g = pixel.g && p.b = pixel.b ->
          run_length := !run_length + 1;
          if !run_length = 62 then flush_run ()
      | _ ->
          flush_run ();
          BinaryIO.set_byte buffer !pos qoi_op_rgb;
          BinaryIO.set_byte buffer (!pos + 1) pixel.r;
          BinaryIO.set_byte buffer (!pos + 2) pixel.g;
          BinaryIO.set_byte buffer (!pos + 3) pixel.b;
          pos := !pos + 4;
          prev_pixel := Some pixel
    in

    for y = 0 to height - 1 do
      for x = 0 to width - 1 do
        encode_pixel pixels.(y).(x)
      done
    done;

    flush_run ();

    (* Write end marker *)
    BinaryIO.set_be32 buffer !pos 0;
    BinaryIO.set_be32 buffer (!pos + 4) end_marker;
    pos := !pos + 8;

    Bytes.sub buffer 0 !pos

  let decode bytes =
    let len = Bytes.length bytes in
    let limit = len - 8 in
    if len < 22 || Bytes.sub_string bytes 0 4 <> magic then
      failwith "Invalid QOI header";
    if Bytes.sub_string bytes limit 8 <> "\000\000\000\000\000\000\000\001" then
      failwith "Invalid QOI end marker";
    let width = BinaryIO.get_be32 bytes 4 in
    let height = BinaryIO.get_be32 bytes 8 in
    let channels = BinaryIO.get_byte bytes 12 in
    let colorspace = BinaryIO.get_byte bytes 13 in
    if (channels <> 3 && channels <> 4) || colorspace > 1 then
      failwith "Invalid QOI channel count or colorspace";
    if width <= 0 || height <= 0 || width > max_int / height then
      failwith "Invalid QOI dimensions";
    let total = width * height in
    let payload = limit - 14 in
    if payload < total / 62 + (if total mod 62 = 0 then 0 else 1) then
      failwith "QOI payload cannot contain the declared number of pixels";

    let black = { r = 0; g = 0; b = 0 } in
    let pixels = Array.make_matrix height width black in
    let index = Array.make 64 (black, 0) in
    let previous = ref black in
    let produced = ref 0 in
    let pos = ref 14 in
    let read_byte () =
      if !pos >= limit then failwith "Truncated QOI chunk";
      let byte = BinaryIO.get_byte bytes !pos in
      incr pos;
      byte
    in
    let emit pixel alpha count =
      if alpha <> 255 then failwith "QOI transparency is not supported by PPM P6";
      if count > total - !produced then failwith "QOI chunk exceeds image dimensions";
      let hash = (pixel.r * 3 + pixel.g * 5 + pixel.b * 7 + alpha * 11) mod 64 in
      index.(hash) <- (pixel, alpha);
      for i = !produced to !produced + count - 1 do
        pixels.(i / width).(i mod width) <- pixel
      done;
      produced := !produced + count;
      previous := pixel
    in
    let shift dr dg db =
      let p = !previous in
      emit {r = (p.r + dr) land 255; g = (p.g + dg) land 255; b = (p.b + db) land 255} 255 1
    in
    while !produced < total do
      let byte = read_byte () in
      if byte = 0xfe || byte = 0xff then begin
        let r = read_byte () in
        let g = read_byte () in
        let b = read_byte () in
        let alpha = if byte = 0xff then read_byte () else 255 in
        emit {r; g; b} alpha 1
      end else match byte lsr 6 with
        | 0 ->
            let pixel, alpha = index.(byte land 63) in
            emit pixel alpha 1
        | 1 ->
            shift (((byte lsr 4) land 3) - 2) (((byte lsr 2) land 3) - 2) ((byte land 3) - 2)
        | 2 ->
            let dg = (byte land 63) - 32 in
            let packed = read_byte () in
            shift (dg + (packed lsr 4) - 8) dg (dg + (packed land 15) - 8)
        | _ -> emit !previous 255 ((byte land 63) + 1)
    done;
    if !pos <> limit then failwith "Extra QOI data after the last pixel";
    (width, height, pixels)

end

(* Main CLI *)
let () =
  match Sys.argv with
  | [| _; "ppm2qoi"; infile; outfile |] ->
      let ppm_data = BinaryIO.read_file infile in
      let (width, height, pixels) = PPM.parse ppm_data in
      let qoi_data = QOI.encode width height pixels in
      BinaryIO.write_file outfile qoi_data;
      Printf.printf "Converted %s to %s (%dx%d)\n" infile outfile width height
  | [| _; "qoi2ppm"; infile; outfile |] ->
      let qoi_data = BinaryIO.read_file infile in
      let (width, height, pixels) = QOI.decode qoi_data in
      let ppm_data = PPM.encode width height pixels in
      BinaryIO.write_file outfile ppm_data;
      Printf.printf "Converted %s to %s (%dx%d)\n" infile outfile width height
  | _ ->
      Printf.eprintf "Usage:\n";
      Printf.eprintf "  %s ppm2qoi <input.ppm> <output.qoi>\n" Sys.argv.(0);
      Printf.eprintf "  %s qoi2ppm <input.qoi> <output.ppm>\n" Sys.argv.(0);
      exit 1
