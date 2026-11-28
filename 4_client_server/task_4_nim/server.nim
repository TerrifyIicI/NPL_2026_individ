import asyncdispatch, asyncnet, strutils, tables, algorithm, parseopt, sequtils, sets, os

# Inverted index: term -> list of (doc_id, term_frequency)
type
  Posting = tuple[docId: string, tf: int]
  InvertedIndex = Table[string, seq[Posting]]
  DocumentStore = Table[string, string]
  SearchResult = tuple[docId: string, score: float]

var
  invertedIndex = initTable[string, seq[Posting]]()
  documents = initTable[string, string]()
  port = 7000

# Simple tokenization: lowercase and split by whitespace
proc splitTerms(text: string): seq[string] =
  result = @[]
  for word in text.toLowerAscii().split():
    if word.len > 0:
      result.add(word)

# Index a document
proc indexDocument(docId: string, text: string): string =
  if docId in documents:
    for term in splitTerms(documents[docId]).toHashSet():
      invertedIndex[term].keepIf(proc(p: Posting): bool = p.docId != docId)
      if invertedIndex[term].len == 0:
        invertedIndex.del(term)

  documents[docId] = text
  var counts = initTable[string, int]()
  for term in splitTerms(text):
    counts[term] = counts.getOrDefault(term) + 1
  for term, count in counts:
    invertedIndex.mgetOrPut(term, @[]).add((docId, count))

  return "INDEXED " & docId & "\n"

# Search for documents matching query
proc search(query: string): string =
  let terms = splitTerms(query).toHashSet()

  if terms.len == 0:
    return "RESULTS 0\n"

  # Collect scores for each document
  var scores = initTable[string, float]()

  var matched = initCountTable[string]()
  for term in terms:
    if invertedIndex.hasKey(term):
      for posting in invertedIndex[term]:
        matched.inc(posting.docId)
        scores[posting.docId] = scores.getOrDefault(posting.docId, 0.0) + posting.tf.float

  # Sort by score descending
  var results: seq[SearchResult] = @[]
  for docId, score in scores:
    if matched[docId] == terms.len:
      results.add((docId, score))

  results.sort(proc(a, b: SearchResult): int =
    if a.score > b.score: -1
    elif a.score < b.score: 1
    else: cmp(a.docId, b.docId)
  )

  # Build response
  var response = "RESULTS " & $results.len & "\n"
  for res in results:
    response.add("DOC " & res.docId & " " & $res.score & "\n")

  return response

# Get statistics
proc stats(): string =
  let numDocs = documents.len
  let numTerms = invertedIndex.len
  return "STATS docs=" & $numDocs & " terms=" & $numTerms & "\n"

# Process a command
proc processCommand(line: string): string =
  let parts = line.strip().split(maxsplit=2)

  if parts.len == 0:
    return "ERROR empty command\n"

  let cmd = parts[0].toUpperAscii()

  case cmd
  of "INDEX":
    if parts.len < 3:
      return "ERROR INDEX requires doc_id and text\n"
    let docId = parts[1]
    let text = parts[2]
    return indexDocument(docId, text)

  of "SEARCH":
    if parts.len < 2:
      return "ERROR SEARCH requires query\n"
    let query = parts[1..^1].join(" ")
    return search(query)

  of "STATS":
    return stats()

  else:
    return "ERROR unknown command\n"

# Handle a client connection asynchronously
proc handleClient(client: AsyncSocket) {.async.} =
  try:
    while true:
      let line = await client.recvLine()
      if line == "":
        break

      let response = processCommand(line)
      await client.send(response)

    client.close()
  except:
    client.close()

# Main server loop
proc serve() {.async.} =
  var server = newAsyncSocket()
  server.setSockOpt(OptReuseAddr, true)
  server.bindAddr(Port(port))
  server.listen()

  echo "Server listening on port ", port

  while true:
    let client = await server.accept()
    asyncCheck handleClient(client)

# Main entry point
proc main() =
  # Parse command line arguments
  var directory = ""
  var p = initOptParser()
  for kind, key, val in p.getopt():
    case kind
    of cmdLongOption:
      if key == "port":
        port = parseInt(val)
      elif key == "dir":
        directory = val
    else:
      discard

  if directory.len > 0:
    if not dirExists(directory):
      quit("Collection directory does not exist: " & directory, 1)
    for path in walkDirRec(directory):
      if path.endsWith(".txt"):
        discard indexDocument(relativePath(path, directory), readFile(path))
    echo "Indexed ", documents.len, " documents"
  waitFor serve()

when isMainModule:
  main()
