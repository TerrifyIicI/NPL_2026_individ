-- $&* gnatmake -O2 raytracer.adb
-- $&* ./raytracer 320 180 4

with Ada.Text_IO;
with Ada.Command_Line;
with Ada.Numerics.Elementary_Functions;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;

procedure Raytracer is
   use Ada.Numerics.Elementary_Functions;

   -- Vector type
   type Vec3 is record
      X, Y, Z : Float;
   end record;

   function "+" (A, B : Vec3) return Vec3 is
     ((A.X + B.X, A.Y + B.Y, A.Z + B.Z));

   function "-" (A, B : Vec3) return Vec3 is
     ((A.X - B.X, A.Y - B.Y, A.Z - B.Z));

   function "*" (A : Vec3; S : Float) return Vec3 is
     ((A.X * S, A.Y * S, A.Z * S));

   function "*" (S : Float; A : Vec3) return Vec3 is
     ((A.X * S, A.Y * S, A.Z * S));

   function Dot (A, B : Vec3) return Float is
     (A.X * B.X + A.Y * B.Y + A.Z * B.Z);

   function Length (V : Vec3) return Float is
     (Sqrt(Dot(V, V)));

   function Normalize (V : Vec3) return Vec3 is
      L : constant Float := Length(V);
   begin
      return (V.X / L, V.Y / L, V.Z / L);
   end Normalize;

   function Cross (A, B : Vec3) return Vec3 is
     ((A.Y * B.Z - A.Z * B.Y, A.Z * B.X - A.X * B.Z, A.X * B.Y - A.Y * B.X));

   -- Ray type
   type Ray is record
      Origin, Direction : Vec3;
   end record;

   function At_Point (R : Ray; T : Float) return Vec3 is
     (R.Origin + R.Direction * T);

   -- Sphere type
   type Sphere is record
      Center : Vec3;
      Radius : Float;
      Color  : Vec3;
   end record;

   -- Scene data
   Sphere_1 : constant Sphere := ((-1.1, 0.75, 0.0), 0.75, (0.8, 0.2, 0.2));
   Sphere_2 : constant Sphere := ((1.0, 0.5, -0.8), 0.5, (0.2, 0.4, 0.9));

   Light_Pos   : constant Vec3 := (-3.0, 6.0, 4.0);
   Light_Color : constant Vec3 := (1.0, 1.0, 1.0);
   Floor_Color : constant Vec3 := (0.65, 0.65, 0.65);
   Background  : constant Vec3 := (0.05, 0.07, 0.12);
   Ambient     : constant Float := 0.1;

   Camera_Pos : constant Vec3 := (0.0, 1.8, 6.0);
   Camera_Target : constant Vec3 := (0.0, 0.8, 0.0);
   Camera_Up : constant Vec3 := (0.0, 1.0, 0.0);
   Vertical_FOV : constant Float := 45.0;

   -- Image parameters
   Width, Height, Num_Tasks : Positive;
   Tile_Size : constant Positive := 16;

   -- Image buffer (shared, non-overlapping writes)
   type Pixel is record
      R, G, B : Natural;
   end record;

   type Image_Buffer is array (Natural range <>, Natural range <>) of Pixel;
   type Image_Buffer_Access is access Image_Buffer;
   Image : Image_Buffer_Access;

   -- Protected dispatcher
   protected Dispatcher is
      procedure Initialize (Total : Positive);
      entry Get_Tile (Tile_ID : out Integer; Done : out Boolean);
      procedure Report_Done (Tile_ID : Integer);
      entry Wait_For_All;
   private
      Next_Tile : Integer := 0;
      Total_Tiles : Natural := 0;
      Completed_Tiles : Natural := 0;
   end Dispatcher;

   protected body Dispatcher is
      procedure Initialize (Total : Positive) is
      begin
         Total_Tiles := Total;
         Next_Tile := 0;
         Completed_Tiles := 0;
      end Initialize;

      entry Get_Tile (Tile_ID : out Integer; Done : out Boolean) when True is
      begin
         if Next_Tile < Total_Tiles then
            Tile_ID := Next_Tile;
            Next_Tile := Next_Tile + 1;
            Done := False;
         else
            Done := True;
         end if;
      end Get_Tile;

      procedure Report_Done (Tile_ID : Integer) is
      begin
         Completed_Tiles := Completed_Tiles + 1;
      end Report_Done;

      entry Wait_For_All when Completed_Tiles = Total_Tiles is
      begin
         null;
      end Wait_For_All;
   end Dispatcher;

   -- Hit test for sphere
   function Hit_Sphere (R : Ray; S : Sphere; T_Min, T_Max : Float; T : out Float) return Boolean is
      OC : constant Vec3 := R.Origin - S.Center;
      A : constant Float := Dot(R.Direction, R.Direction);
      Half_B : constant Float := Dot(OC, R.Direction);
      C : constant Float := Dot(OC, OC) - S.Radius * S.Radius;
      Discriminant : constant Float := Half_B * Half_B - A * C;
      Sqrt_D : Float;
      Root : Float;
   begin
      if Discriminant < 0.0 then
         return False;
      end if;

      Sqrt_D := Sqrt(Discriminant);
      Root := (-Half_B - Sqrt_D) / A;
      if Root < T_Min or Root > T_Max then
         Root := (-Half_B + Sqrt_D) / A;
         if Root < T_Min or Root > T_Max then
            return False;
         end if;
      end if;

      T := Root;
      return True;
   end Hit_Sphere;

   -- Hit test for floor (y = 0 plane)
   function Hit_Floor (R : Ray; T_Min, T_Max : Float; T : out Float) return Boolean is
   begin
      if abs(R.Direction.Y) < 1.0e-6 then
         return False;
      end if;

      T := -R.Origin.Y / R.Direction.Y;
      return T >= T_Min and T <= T_Max;
   end Hit_Floor;

   -- Check if point is in shadow
   function In_Shadow (Point : Vec3) return Boolean is
      Shadow_Ray : constant Ray := (Point, Normalize(Light_Pos - Point));
      Light_Distance : constant Float := Length(Light_Pos - Point);
      T : Float;
   begin
      if Hit_Sphere(Shadow_Ray, Sphere_1, 0.001, Light_Distance, T) then
         return True;
      end if;
      if Hit_Sphere(Shadow_Ray, Sphere_2, 0.001, Light_Distance, T) then
         return True;
      end if;
      return False;
   end In_Shadow;

   -- Clamp color component to byte range
   function To_Byte (V : Float) return Natural is
      Clamped : constant Float := Float'Max(0.0, Float'Min(1.0, V));
   begin
      return Natural(Clamped * 255.0);
   end To_Byte;

   -- Render a single ray
   function Trace_Ray (R : Ray) return Vec3 is
      T_Sphere_1, T_Sphere_2, T_Floor : Float;
      T_Min : constant Float := 0.001;
      T_Max : constant Float := 1000.0;
      Closest_T : Float := T_Max;
      Hit_Type : Integer := 0; -- 0=none, 1=sphere1, 2=sphere2, 3=floor
      Hit_Point, Normal, Light_Dir : Vec3;
      Diffuse, Lighting : Float;
      Color : Vec3;
   begin
      -- Check sphere 1
      if Hit_Sphere(R, Sphere_1, T_Min, T_Max, T_Sphere_1) and then T_Sphere_1 < Closest_T then
         Closest_T := T_Sphere_1;
         Hit_Type := 1;
      end if;

      -- Check sphere 2
      if Hit_Sphere(R, Sphere_2, T_Min, T_Max, T_Sphere_2) and then T_Sphere_2 < Closest_T then
         Closest_T := T_Sphere_2;
         Hit_Type := 2;
      end if;

      -- Check floor
      if Hit_Floor(R, T_Min, T_Max, T_Floor) and then T_Floor < Closest_T then
         Closest_T := T_Floor;
         Hit_Type := 3;
      end if;

      -- No hit - return background
      if Hit_Type = 0 then
         return Background;
      end if;

      -- Compute shading
      Hit_Point := At_Point(R, Closest_T);

      case Hit_Type is
         when 1 =>
            Normal := Normalize(Hit_Point - Sphere_1.Center);
            Color := Sphere_1.Color;
         when 2 =>
            Normal := Normalize(Hit_Point - Sphere_2.Center);
            Color := Sphere_2.Color;
         when 3 =>
            Normal := (0.0, 1.0, 0.0);
            Color := Floor_Color;
         when others =>
            return Background;
      end case;

      Light_Dir := Normalize(Light_Pos - Hit_Point);
      Diffuse := Float'Max(0.0, Dot(Normal, Light_Dir));

      if In_Shadow(Hit_Point) then
         Lighting := Ambient;
      else
         Lighting := Ambient + Diffuse;
      end if;

      return (Color.X * Lighting * Light_Color.X,
              Color.Y * Lighting * Light_Color.Y,
              Color.Z * Lighting * Light_Color.Z);
   end Trace_Ray;

   -- Task type for workers
   task type Worker;

   task body Worker is
      Tile_ID : Integer;
      Done : Boolean;
      Tiles_X : constant Positive := (Width + Tile_Size - 1) / Tile_Size;
      Tile_Y, Tile_X : Natural;
      Start_X, Start_Y, End_X, End_Y : Natural;
      Forward, Right, Up : Vec3;
      Viewport_Height, Viewport_Width, Focal_Length : Float;
      Viewport_U, Viewport_V, Viewport_Upper_Left, Pixel_Delta_U, Pixel_Delta_V : Vec3;
      U, V : Float;
      Pixel_Center : Vec3;
      Ray_Dir : Ray;
      Color : Vec3;
   begin
      -- Setup camera (same for all workers, read-only)
      Forward := Normalize(Camera_Target - Camera_Pos);
      Right := Normalize(Cross(Forward, Camera_Up));
      Up := Cross(Right, Forward);

      Focal_Length := Length(Camera_Target - Camera_Pos);
      Viewport_Height := 2.0 * Tan(Vertical_FOV * 3.14159265 / 360.0) * Focal_Length;
      Viewport_Width := Viewport_Height * Float(Width) / Float(Height);

      Viewport_U := Right * Viewport_Width;
      Viewport_V := Up * (-Viewport_Height);

      Viewport_Upper_Left := Camera_Pos + Forward * Focal_Length
                             - Viewport_U * 0.5 - Viewport_V * 0.5;

      Pixel_Delta_U := Viewport_U * (1.0 / Float(Width));
      Pixel_Delta_V := Viewport_V * (1.0 / Float(Height));

      loop
         Dispatcher.Get_Tile(Tile_ID, Done);
         exit when Done;

         Tile_Y := Tile_ID / Tiles_X;
         Tile_X := Tile_ID mod Tiles_X;

         Start_X := Tile_X * Tile_Size;
         Start_Y := Tile_Y * Tile_Size;
         End_X := Natural'Min(Start_X + Tile_Size, Width);
         End_Y := Natural'Min(Start_Y + Tile_Size, Height);

         for Y in Start_Y .. End_Y - 1 loop
            for X in Start_X .. End_X - 1 loop
               U := Float(X) + 0.5;
               V := Float(Y) + 0.5;

               Pixel_Center := Viewport_Upper_Left + Pixel_Delta_U * U + Pixel_Delta_V * V;
               Ray_Dir := (Camera_Pos, Normalize(Pixel_Center - Camera_Pos));

               Color := Trace_Ray(Ray_Dir);

               Image(Y, X) := (To_Byte(Color.X), To_Byte(Color.Y), To_Byte(Color.Z));
            end loop;
         end loop;

         Dispatcher.Report_Done(Tile_ID);
      end loop;
   end Worker;

   -- Worker array
   type Worker_Array is array (Positive range <>) of Worker;
   type Worker_Array_Access is access Worker_Array;
   Workers : Worker_Array_Access;

   -- Write PPM file
   procedure Write_PPM is
      use Ada.Streams.Stream_IO;
      File : File_Type;
      Stream : Stream_Access;
      Header : constant String := "P6" & ASCII.LF &
                        Ada.Strings.Fixed.Trim(Integer'Image(Width), Ada.Strings.Both) & " " &
                        Ada.Strings.Fixed.Trim(Integer'Image(Height), Ada.Strings.Both) & ASCII.LF &
                        "255" & ASCII.LF;
   begin
      Create(File, Out_File, "output.ppm");
      Stream := Ada.Streams.Stream_IO.Stream(File);

      -- Write header
      String'Write(Stream, Header);

      -- Write binary pixel data
      for Y in 0 .. Height - 1 loop
         for X in 0 .. Width - 1 loop
            Character'Write(Stream, Character'Val(Image(Y, X).R));
            Character'Write(Stream, Character'Val(Image(Y, X).G));
            Character'Write(Stream, Character'Val(Image(Y, X).B));
         end loop;
      end loop;

      Close(File);
   end Write_PPM;

begin
   -- Parse command line
   if Ada.Command_Line.Argument_Count /= 3 then
      Ada.Text_IO.Put_Line("Usage: raytracer <width> <height> <num_tasks>");
      return;
   end if;

   Width := Positive'Value(Ada.Command_Line.Argument(1));
   Height := Positive'Value(Ada.Command_Line.Argument(2));
   Num_Tasks := Positive'Value(Ada.Command_Line.Argument(3));

   Ada.Text_IO.Put_Line("Rendering " & Integer'Image(Width) & "x" & Integer'Image(Height) &
                        " with" & Integer'Image(Num_Tasks) & " tasks...");

   -- Allocate image buffer
   Image := new Image_Buffer(0 .. Height - 1, 0 .. Width - 1);

   -- Initialize dispatcher
   declare
      Tiles_X : constant Positive := (Width + Tile_Size - 1) / Tile_Size;
      Tiles_Y : constant Positive := (Height + Tile_Size - 1) / Tile_Size;
      Total : constant Positive := Tiles_X * Tiles_Y;
   begin
      Dispatcher.Initialize(Total);
      Ada.Text_IO.Put_Line("Total tiles:" & Integer'Image(Total));
   end;

   -- Create workers
   Workers := new Worker_Array(1 .. Num_Tasks);

   -- Wait until every tile has been fully written before saving the image.
   Dispatcher.Wait_For_All;

   Ada.Text_IO.Put_Line("Writing output.ppm...");
   Write_PPM;
   Ada.Text_IO.Put_Line("Done!");

end Raytracer;
