#!/usr/bin/env groovy

import groovy.json.JsonSlurper
import groovy.json.JsonOutput
import java.nio.file.*
import java.security.MessageDigest

// Template parser: converts {stem}, {ext}, {n}, {n:03} into actual values
def applyTemplate(String template, Path file, int index) {
    def stem = file.fileName.toString().replaceAll(/\.[^.]+$/, '')
    def ext = file.fileName.toString().find(/\.[^.]+$/) ?: ''

    def result = template
    result = result.replace('{stem}', stem)
    result = result.replace('{ext}', ext)

    // Handle {n:03} format with padding
    def paddedPattern = /\{n:(\d{1,6})\}/
    def matcher = result =~ paddedPattern
    while (matcher.find()) {
        def width = matcher.group(1).toInteger()
        def padded = String.format("%0${width}d", index)
        result = result.replaceFirst(paddedPattern, padded)
    }

    // Handle simple {n}
    result = result.replaceAll(/\{n\}/, index.toString())

    return result
}

// Calculate SHA-256 hash of a file
def calculateSHA256(Path file) {
    def digest = MessageDigest.getInstance('SHA-256')
    Files.newInputStream(file).withCloseable { stream ->
        def buffer = new byte[8192]
        int read
        while ((read = stream.read(buffer)) != -1) {
            digest.update(buffer, 0, read)
        }
    }
    return digest.digest().encodeHex().toString()
}

// Command: plan
def cmdPlan(Map opts) {
    def dir = Paths.get(opts.dir)
    def template = opts.template
    def outFile = opts.out

    if (!Files.isDirectory(dir)) {
        println "Error: ${opts.dir} is not a directory"
        System.exit(1)
    }

    // Collect files, sort, and build operations
    def files = Files.list(dir).withCloseable { stream ->
        stream.filter { Files.isRegularFile(it) }.collect()
    }
    def operations = files
        .sort { it.fileName.toString() }
        .withIndex(1)
        .collect { file, idx ->
            def targetName = applyTemplate(template, file, idx)
            [
                operation_id: idx - 1,
                source_name: file.fileName.toString(),
                target_name: targetName,
                size: Files.size(file),
                sha256: calculateSHA256(file)
            ]
        }

    // Check for conflicts: duplicate target names
    def targetNames = operations.collect { it.target_name }
    def duplicates = targetNames.countBy { it }.findAll { k, v -> v > 1 }.keySet()

    // Check if target already exists
    def existingTargets = operations.findAll { op ->
        Files.exists(dir.resolve(op.target_name)) &&
        op.source_name != op.target_name
    }

    def conflicts = duplicates.size() + existingTargets.size()

    println "Files: ${operations.size()}"
    println "Conflicts: ${conflicts}"

    if (conflicts > 0) {
        if (duplicates) {
            println "Duplicate targets: ${duplicates.join(', ')}"
        }
        if (existingTargets) {
            println "Existing targets would be overwritten: ${existingTargets.collect { it.target_name }.join(', ')}"
        }
        System.exit(1)
    } else {
        println "Ready to apply"
    }

    // Generate plan
    def plan = [
        plan_id: UUID.randomUUID().toString(),
        directory: dir.toAbsolutePath().toString(),
        operations: operations
    ]

    // Write plan to file
    new File(outFile).text = JsonOutput.prettyPrint(JsonOutput.toJson(plan))
}

// Command: apply
def cmdApply(Map opts) {
    def planFile = opts.plan
    def journalFile = opts.journal

    if (!new File(planFile).exists()) {
        println "Error: plan file ${planFile} not found"
        System.exit(1)
    }

    def plan = new JsonSlurper().parse(new File(planFile))
    def dir = Paths.get(plan.directory)

    def journal = Paths.get(journalFile)
    Files.createFile(journal)

    def successful = 0

    plan.operations.each { op ->
        def source = dir.resolve(op.source_name)
        def target = dir.resolve(op.target_name)

        // Skip if source and target are the same
        if (op.source_name == op.target_name) {
            return
        }

        // Verify source exists
        if (!Files.exists(source)) {
            println "Error: source file ${op.source_name} not found"
            System.exit(1)
        }

        // Verify hash before renaming
        def currentHash = calculateSHA256(source)
        if (currentHash != op.sha256) {
            println "Error: file ${op.source_name} was modified since plan creation"
            System.exit(1)
        }

        // Perform rename
        Files.move(source, target)

        // Log to journal
        def entry = [
            operation_id: op.operation_id,
            directory: dir.toAbsolutePath().toString(),
            source_name: op.source_name,
            target_name: op.target_name,
            sha256: op.sha256
        ]
        Files.writeString(journal, JsonOutput.toJson(entry) + '\n', StandardOpenOption.APPEND)
        successful++
    }

    println "Renamed ${successful} files"
}

// Command: undo
def cmdUndo(Map opts) {
    def journalFile = opts.journal

    if (!new File(journalFile).exists()) {
        println "Error: journal file ${journalFile} not found"
        System.exit(1)
    }

    def entries = new File(journalFile).readLines()
        .findAll { it.trim() }
        .collect { new JsonSlurper().parseText(it) }
        .reverse() // Undo in reverse order

    def successful = 0

    entries.each { entry ->
        // Older journal entries used the directory from which undo was run.
        def dir = Paths.get(entry.directory ?: '.').toAbsolutePath()
        def source = dir.resolve(entry.target_name)
        def target = dir.resolve(entry.source_name)

        // Check if file exists at target location
        if (!Files.exists(source)) {
            println "Warning: file ${entry.target_name} not found, skipping"
            return
        }

        // Verify hash before undoing
        def currentHash = calculateSHA256(source)
        if (currentHash != entry.sha256) {
            println "Error: file ${entry.target_name} was modified after rename, cannot undo safely"
            System.exit(1)
        }

        // Undo rename
        Files.move(source, target)
        successful++
    }

    println "Undone ${successful} renames"
}

// Main: parse arguments
def parseArgs(String[] args) {
    if (args.length == 0) {
        println "Usage: groovy rename.groovy <command> [options]"
        println "Commands: plan, apply, undo"
        System.exit(1)
    }

    def command = args[0]
    def opts = [:]

    for (int i = 1; i < args.length; i++) {
        if (args[i].startsWith('--')) {
            def key = args[i].substring(2)
            if (i + 1 < args.length && !args[i + 1].startsWith('--')) {
                opts[key] = args[i + 1]
                i++
            }
        }
    }

    return [command: command, options: opts]
}

def parsed = parseArgs(args)

switch (parsed.command) {
    case 'plan':
        cmdPlan(parsed.options)
        break
    case 'apply':
        cmdApply(parsed.options)
        break
    case 'undo':
        cmdUndo(parsed.options)
        break
    default:
        println "Unknown command: ${parsed.command}"
        System.exit(1)
}
