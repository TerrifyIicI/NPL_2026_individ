import java.nio.ByteBuffer
import java.nio.CharBuffer
import java.nio.channels.FileChannel
import java.nio.charset.CharsetDecoder
import java.nio.charset.CoderResult
import java.nio.charset.CodingErrorAction
import java.nio.file.Path
import java.nio.file.StandardOpenOption
import kotlin.system.exitProcess

data class ViewerConfig(
    val filePath: Path,
    val pageSize: Int = 10,
    val indexStride: Int = 100
)

data class SparseIndex(
    val lineOffsets: MutableMap<Long, Long> = mutableMapOf(),
    var totalLines: Long = 0
)

class LogViewer(private val config: ViewerConfig) {
    private val index = SparseIndex()
    private var currentLine: Long = 1

    init {
        buildIndex()
    }

    private fun buildIndex() {
        FileChannel.open(config.filePath, StandardOpenOption.READ).use { channel ->
            val buffer = ByteBuffer.allocate(8192)
            var byteOffset = 0L
            var lineNumber = 1L

            // Store offset of first line
            index.lineOffsets[1] = 0L

            var lastByteWasLF = false

            while (channel.read(buffer) > 0) {
                buffer.flip()

                while (buffer.hasRemaining()) {
                    val b = buffer.get()

                    if (b == '\n'.code.toByte()) {
                        lineNumber++
                        val lineStart = byteOffset + 1

                        // Store index point at stride intervals
                        if (lineNumber % config.indexStride == 0L) {
                            index.lineOffsets[lineNumber] = lineStart
                        }
                        lastByteWasLF = true
                    } else {
                        lastByteWasLF = false
                    }
                    byteOffset++
                }

                buffer.clear()
            }

            // Total lines: if file is empty, 0 lines
            // If file ends with LF, lineNumber is correct (the LF incremented it)
            // If file doesn't end with LF, we have one more line than LF count
            index.totalLines = if (byteOffset == 0L) {
                0L
            } else if (lastByteWasLF) {
                lineNumber - 1  // Don't count empty line after trailing LF
            } else {
                lineNumber  // File doesn't end with LF, count the last line
            }
        }
    }

    fun displayPage(startLine: Long) {
        if (startLine < 1 || startLine > index.totalLines) {
            println("Error: Line $startLine out of range (1-${index.totalLines})")
            return
        }

        val endLine = minOf(startLine + config.pageSize - 1, index.totalLines)
        val lines = readLines(startLine, config.pageSize)

        println("Lines $startLine-$endLine of ${index.totalLines}:")
        lines.forEachIndexed { idx, line ->
            val lineNum = startLine + idx
            println("  $lineNum: $line")
        }

        currentLine = startLine
    }

    private fun readLines(startLine: Long, count: Int): List<String> {
        FileChannel.open(config.filePath, StandardOpenOption.READ).use { channel ->
            // Find closest indexed line before or at startLine
            val indexedLine = index.lineOffsets.keys
                .filter { it <= startLine }
                .maxOrNull() ?: 1L

            val startOffset = index.lineOffsets[indexedLine] ?: 0L
            channel.position(startOffset)

            val byteBuffer = ByteBuffer.allocate(8192)
            val charBuffer = CharBuffer.allocate(8192)
            val decoder = Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPLACE)
                .onUnmappableCharacter(CodingErrorAction.REPLACE)

            val lines = mutableListOf<String>()
            var currentLineNum = indexedLine
            val currentLineBuilder = StringBuilder()

            var endOfInput = false
            while (lines.size < count && !endOfInput) {
                val bytesRead = channel.read(byteBuffer)
                if (bytesRead == -1) {
                    endOfInput = true
                }

                byteBuffer.flip()

                val result = decoder.decode(byteBuffer, charBuffer, endOfInput)

                byteBuffer.compact()
                charBuffer.flip()

                while (charBuffer.hasRemaining() && lines.size < count) {
                    val ch = charBuffer.get()

                    if (ch == '\n') {
                        // End of line
                        if (currentLineNum >= startLine) {
                            val lineText = currentLineBuilder.toString()
                            // Remove trailing CR if present (CRLF handling)
                            lines.add(lineText.trimEnd('\r'))
                        }
                        currentLineBuilder.clear()
                        currentLineNum++
                    } else {
                        if (currentLineNum >= startLine) {
                            currentLineBuilder.append(ch)
                        }
                    }
                }

                charBuffer.clear()

                if (bytesRead == -1) {
                    break
                }
            }

            // Handle last line without trailing newline
            if (currentLineBuilder.isNotEmpty() && currentLineNum >= startLine && lines.size < count) {
                lines.add(currentLineBuilder.toString().trimEnd('\r'))
            }

            return lines
        }
    }

    fun findText(searchText: String, fromLine: Long = currentLine): Long? {
        FileChannel.open(config.filePath, StandardOpenOption.READ).use { channel ->
            // Find closest indexed line before or at fromLine
            val indexedLine = index.lineOffsets.keys
                .filter { it <= fromLine }
                .maxOrNull() ?: 1L

            val startOffset = index.lineOffsets[indexedLine] ?: 0L
            channel.position(startOffset)

            val byteBuffer = ByteBuffer.allocate(8192)
            val charBuffer = CharBuffer.allocate(8192)
            val decoder = Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPLACE)
                .onUnmappableCharacter(CodingErrorAction.REPLACE)

            var currentLineNum = indexedLine
            val currentLineBuilder = StringBuilder()

            var endOfInput = false
            while (!endOfInput) {
                val bytesRead = channel.read(byteBuffer)
                if (bytesRead == -1) {
                    endOfInput = true
                }

                byteBuffer.flip()

                val result = decoder.decode(byteBuffer, charBuffer, endOfInput)

                byteBuffer.compact()
                charBuffer.flip()

                while (charBuffer.hasRemaining()) {
                    val ch = charBuffer.get()

                    if (ch == '\n') {
                        // End of line
                        if (currentLineNum >= fromLine) {
                            val lineText = currentLineBuilder.toString().trimEnd('\r')
                            if (lineText.contains(searchText)) {
                                return currentLineNum
                            }
                        }
                        currentLineBuilder.clear()
                        currentLineNum++
                    } else {
                        if (currentLineNum >= fromLine) {
                            currentLineBuilder.append(ch)
                        }
                    }
                }

                charBuffer.clear()

                if (bytesRead == -1) {
                    break
                }
            }

            // Check last line
            if (currentLineBuilder.isNotEmpty() && currentLineNum >= fromLine) {
                val lineText = currentLineBuilder.toString().trimEnd('\r')
                if (lineText.contains(searchText)) {
                    return currentLineNum
                }
            }

            return null
        }
    }

    fun runInteractive() {
        if (index.totalLines == 0L) {
            println("File is empty (0 lines)")
            return
        }

        displayPage(1)

        while (true) {
            print("\nCommand (GOTO <line> | NEXT | PREV | FIND <text> | QUIT): ")
            val input = readlnOrNull()?.trim() ?: break

            if (input.isEmpty()) continue

            val parts = input.split(" ", limit = 2)
            val command = parts[0].uppercase()

            when (command) {
                "GOTO" -> {
                    if (parts.size < 2) {
                        println("Usage: GOTO <line>")
                        continue
                    }
                    val lineNum = parts[1].toLongOrNull()
                    if (lineNum == null) {
                        println("Invalid line number")
                        continue
                    }
                    displayPage(lineNum)
                }

                "NEXT" -> {
                    val nextLine = currentLine + config.pageSize
                    if (nextLine > index.totalLines) {
                        println("Already at end of file")
                    } else {
                        displayPage(nextLine)
                    }
                }

                "PREV" -> {
                    val prevLine = maxOf(1L, currentLine - config.pageSize)
                    displayPage(prevLine)
                }

                "FIND" -> {
                    if (parts.size < 2) {
                        println("Usage: FIND <text>")
                        continue
                    }
                    val searchText = parts[1]
                    val foundLine = findText(searchText)
                    if (foundLine != null) {
                        println("Found at line $foundLine")
                        displayPage(foundLine)
                    } else {
                        println("Text not found")
                    }
                }

                "QUIT" -> {
                    println("Goodbye!")
                    return
                }

                else -> {
                    println("Unknown command. Available: GOTO, NEXT, PREV, FIND, QUIT")
                }
            }
        }
    }
}

fun parseArgs(args: Array<String>): ViewerConfig? {
    var filePath: Path? = null
    var pageSize = 10
    var indexStride = 100

    var i = 0
    while (i < args.size) {
        when (args[i]) {
            "--file" -> {
                if (i + 1 < args.size) {
                    filePath = Path.of(args[i + 1])
                    i += 2
                } else {
                    println("Error: --file requires a path")
                    return null
                }
            }
            "--page-size" -> {
                if (i + 1 < args.size) {
                    pageSize = args[i + 1].toIntOrNull() ?: run {
                        println("Error: --page-size must be a number")
                        return null
                    }
                    i += 2
                } else {
                    println("Error: --page-size requires a number")
                    return null
                }
            }
            "--index-stride" -> {
                if (i + 1 < args.size) {
                    indexStride = args[i + 1].toIntOrNull() ?: run {
                        println("Error: --index-stride must be a number")
                        return null
                    }
                    i += 2
                } else {
                    println("Error: --index-stride requires a number")
                    return null
                }
            }
            else -> {
                println("Unknown argument: ${args[i]}")
                return null
            }
        }
    }

    if (filePath == null) {
        println("Error: --file is required")
        return null
    }

    if (pageSize <= 0 || indexStride <= 0) {
        println("Error: --page-size and --index-stride must be positive")
        return null
    }

    return ViewerConfig(filePath, pageSize, indexStride)
}

fun main(args: Array<String>) {
    val config = parseArgs(args) ?: run {
        println("Usage: java -jar viewer.jar --file <path> [--page-size 10] [--index-stride 100]")
        exitProcess(1)
    }

    try {
        val viewer = LogViewer(config)
        viewer.runInteractive()
    } catch (e: Exception) {
        println("Error: ${e.message}")
        exitProcess(1)
    }
}
