(* $&* poly --script astar.sml map.txt *)
(* $&* poly --script astar.sml blocked.txt *)

(* A* Pathfinding with Recursion and Functional Data Structures *)

(* Position on the grid *)
type pos = int * int

(* Node in the search tree *)
type node = {
  pos: pos,
  g: real,      (* cost from start *)
  f: real,      (* g + h *)
  parent: pos option
}

(* Map representation *)
type gridmap = {
  width: int,
  height: int,
  cells: char Array2.array,
  start: pos,
  goal: pos,
  minStepCost: real,
  diagonal: bool
}

(* Priority Queue Signature *)
signature PRIORITY_QUEUE = sig
  type 'a queue
  val empty : 'a queue
  val isEmpty : 'a queue -> bool
  val insert : ('a * real) -> 'a queue -> 'a queue
  val extractMin : 'a queue -> (('a * real) * 'a queue) option
  val filter : ('a -> bool) -> 'a queue -> 'a queue
end

(* Priority queue implemented as a sorted immutable list. *)
structure PriorityQueue :> PRIORITY_QUEUE = struct
  type 'a queue = ('a * real) list

  val empty = []

  fun isEmpty q = null q

  fun insert (x, p) q =
    let
      fun ins [] = [(x, p)]
        | ins ((y, py)::ys) =
            if p < py then (x, p)::(y, py)::ys
            else (y, py)::(ins ys)
    in
      ins q
    end

  fun extractMin [] = NONE
    | extractMin ((x, p)::xs) = SOME ((x, p), xs)

  fun filter predicate q = List.filter (fn (x, _) => predicate x) q
end

(* Helper functions *)
fun getCost #"." = 1.0
  | getCost #"," = 2.0
  | getCost #"^" = 5.0
  | getCost #"S" = 1.0
  | getCost #"G" = 1.0
  | getCost _ = ~1.0  (* obstacle *)

fun isWalkable c = getCost c >= 0.0

fun inBounds (x, y) (w, h) = x >= 0 andalso y >= 0 andalso x < w andalso y < h

fun getCell (x, y) (cells: char Array2.array) =
  Array2.sub(cells, y, x)

fun manhattan (x1, y1) (x2, y2) =
  Real.fromInt(abs(x1 - x2) + abs(y1 - y2))

fun octile (x1, y1) (x2, y2) =
  let
    val dx = Real.fromInt(abs(x1 - x2))
    val dy = Real.fromInt(abs(y1 - y2))
    val dmin = Real.min(dx, dy)
    val dmax = Real.max(dx, dy)
  in
    dmin * 1.414213562 + (dmax - dmin)
  end

fun heuristic (gridmap: gridmap) start =
  let
    val distance = if #diagonal gridmap then octile else manhattan
  in
    #minStepCost gridmap * distance start (#goal gridmap)
  end

(* Get neighbors of a position *)
fun getNeighbors (x, y) diagonal width height =
  let
    val cardinal = [(x+1,y), (x-1,y), (x,y+1), (x,y-1)]
    val diag = [(x+1,y+1), (x+1,y-1), (x-1,y+1), (x-1,y-1)]
    val all = if diagonal then cardinal @ diag else cardinal
  in
    List.filter (fn p => inBounds p (width, height)) all
  end

(* Check if position is in closed set *)
fun inClosedSet pos [] = false
  | inClosedSet pos (p::ps) = pos = p orelse inClosedSet pos ps

(* Remove from open set *)
fun removeFromOpen pos q =
  PriorityQueue.filter (fn (n: node) => #pos n <> pos) q

(* Reconstruct path recursively *)
fun reconstructPath' pos parent_map acc =
  case parent_map pos of
    NONE => pos::acc
  | SOME p => reconstructPath' p parent_map (pos::acc)

fun reconstructPath goal parent_map =
  reconstructPath' goal parent_map []

(* Main A* algorithm - RECURSIVE *)
fun astar' (openSet: node PriorityQueue.queue) closedSet parentMap gMap (gridmap: gridmap) nodesExpanded =
  case PriorityQueue.extractMin openSet of
    NONE => (NONE, nodesExpanded)  (* No path found *)
  | SOME ((current, _), openSet') =>
      if #pos current = #goal gridmap then
        let
          val path = reconstructPath (#pos current) parentMap
          val finalCost = case gMap (#pos current) of
                           SOME g => g
                         | NONE => 0.0
        in
          (SOME (path, finalCost), nodesExpanded)
        end
      else
        let
          val closedSet' = (#pos current)::closedSet
          val neighbors = getNeighbors (#pos current) (#diagonal gridmap)
                                       (#width gridmap) (#height gridmap)

          fun processNeighbor (neighbor, (openS, parentM, gM)) =
            let
              val cellCost = getCost (getCell neighbor (#cells gridmap))
            in
              if not (isWalkable (getCell neighbor (#cells gridmap)))
                 orelse inClosedSet neighbor closedSet' then
                (openS, parentM, gM)
              else
                let
                  val moveCost = if #diagonal gridmap andalso
                                   (#1 neighbor <> #1 (#pos current)) andalso
                                   (#2 neighbor <> #2 (#pos current))
                                then 1.414213562  (* diagonal *)
                                else 1.0          (* cardinal *)
                  val tentativeG = #g current + cellCost * moveCost
                  val oldG = case gM neighbor of
                              SOME g => g
                            | NONE => Real.posInf
                in
                  if tentativeG < oldG then
                    let
                      val h = heuristic gridmap neighbor
                      val f = tentativeG + h
                      val newNode = {pos=neighbor, g=tentativeG, f=f, parent=SOME (#pos current)}
                      val openS' = removeFromOpen neighbor openS
                      val openS'' = PriorityQueue.insert (newNode, f) openS'
                      fun updateParent p = if p = neighbor then SOME (#pos current) else parentM p
                      fun updateG p = if p = neighbor then SOME tentativeG else gM p
                    in
                      (openS'', updateParent, updateG)
                    end
                  else
                    (openS, parentM, gM)
                end
            end

          val (openSet'', parentMap', gMap') =
            foldl processNeighbor (openSet', parentMap, gMap) neighbors
        in
          astar' openSet'' closedSet' parentMap' gMap' gridmap (nodesExpanded + 1)
        end

fun astar (gridmap: gridmap) =
  let
    val startNode: node = {
      pos = #start gridmap,
      g = 0.0,
      f = heuristic gridmap (#start gridmap),
      parent = NONE
    }
    val openSet = PriorityQueue.insert (startNode, #f startNode) PriorityQueue.empty
    val closedSet = []
    fun parentMap _ = NONE
    fun gMap p = if p = #start gridmap then SOME 0.0 else NONE
  in
    astar' openSet closedSet parentMap gMap gridmap 0
  end

(* Parse map from file *)
fun parseMap filename =
  let
    val inStream = TextIO.openIn filename
    fun readLine () = TextIO.inputLine inStream

    (* Read dimensions *)
    val dimLine = valOf (readLine())
    val (width, height) =
      case map (valOf o Int.fromString) (String.tokens Char.isSpace dimLine) of
        [w, h] => if w > 0 andalso h > 0 then (w, h)
                  else raise Fail "Map dimensions must be positive"
      | _ => raise Fail "Expected width and height"

    (* Read grid *)
    val cells = Array2.array(height, width, #" ")
    fun readGrid 0 = ()
      | readGrid n =
          let
            val line = valOf (readLine())
            val chars = String.substring(line, 0, Int.min(width, String.size line))
            fun fillRow col =
              if col >= width then ()
              else (Array2.update(cells, height - n, col, String.sub(chars, col));
                    fillRow (col + 1))
          in
            fillRow 0;
            readGrid (n - 1)
          end
    val _ = readGrid height

    (* Read start *)
    val startLine = valOf (readLine())
    val (sx, sy) =
      case map (valOf o Int.fromString) (String.tokens Char.isSpace startLine) of
        [x, y] => (x, y)
      | _ => raise Fail "Expected start coordinates"

    (* Read goal *)
    val goalLine = valOf (readLine())
    val (gx, gy) =
      case map (valOf o Int.fromString) (String.tokens Char.isSpace goalLine) of
        [x, y] => (x, y)
      | _ => raise Fail "Expected goal coordinates"

    (* Read diagonal flag *)
    val diagLine = valOf (readLine())
    val diagonal = case String.tokens Char.isSpace diagLine of
                     ["0"] => false
                   | ["1"] => true
                   | _ => raise Fail "Diagonal flag must be 0 or 1"

    val _ = TextIO.closeIn inStream
    fun validEndpoint p = inBounds p (width, height) andalso isWalkable (getCell p cells)
    val _ = if validEndpoint (sx, sy) andalso validEndpoint (gx, gy) then ()
            else raise Fail "Start and goal must be walkable cells"
    val minStepCost = Array2.foldi Array2.RowMajor
      (fn (_, _, cell, best) =>
        let val cost = getCost cell
        in if cost > 0.0 then Real.min (best, cost) else best end)
      Real.posInf {base=cells, row=0, col=0, nrows=NONE, ncols=NONE}
  in
    {
      width = width,
      height = height,
      cells = cells,
      start = (sx, sy),
      goal = (gx, gy),
      minStepCost = minStepCost,
      diagonal = diagonal
    } : gridmap
  end

(* Format position for output *)
fun posToString (x, y) = "(" ^ Int.toString x ^ "," ^ Int.toString y ^ ")"

fun pathToString [] = ""
  | pathToString [p] = posToString p
  | pathToString (p::ps) = posToString p ^ " -> " ^ pathToString ps

(* Main function *)
fun main () =
  let
    val args = case CommandLine.arguments() of
                 "--script" :: _ :: rest => rest
               | rest => rest
  in
    if List.length args < 1 then
      print "Usage: astar <map_file>\n"
    else
      let
        val filename = hd args
        val gridmap = parseMap filename
        val (result, nodesExpanded) = astar gridmap
      in
        case result of
          NONE => print "NO_PATH\n"
        | SOME (path, cost) =>
            (print "Path found\n";
             print ("Cost: " ^ Real.toString cost ^ "\n");
             print ("Length: " ^ Int.toString (List.length path - 1) ^ "\n");
             print ("Path: " ^ pathToString path ^ "\n");
             print ("Nodes expanded: " ^ Int.toString nodesExpanded ^ "\n"))
      end
  end

val _ = main()
