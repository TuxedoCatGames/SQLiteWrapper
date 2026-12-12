//
//  ContentView.swift
//  SQLiteWrapper
//
//  Created by Robert Keifer on 12/9/26.
//

import SwiftUI
import SQLite3
import UniformTypeIdentifiers

// SQLite transient destructor so Swift strings are safely copied by SQLite
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct ResultRow: Identifiable {
    let id: Int
    let values: [String]
}

struct QueryExecutionResult {
    let columns: [String]
    let rows: [ResultRow]
    let message: String
    let isError: Bool
}

struct SQLiteWrapper {
    static func listTables(at url: URL, readOnly: Bool) throws -> [String] {
        var db: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK else {
            defer { if db != nil { sqlite3_close(db) } }
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite open error"
            throw NSError(domain: "SQLiteWrapper", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        defer { sqlite3_close(db) }

        let sql = """
        SELECT name FROM sqlite_master
        WHERE type IN ('table', 'view')
          AND name NOT LIKE 'sqlite_%'
        ORDER BY name ASC;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Failed to prepare table query"
            throw NSError(domain: "SQLiteWrapper", code: 2, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        defer { sqlite3_finalize(stmt) }

        var tables: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(stmt, 0) {
                tables.append(String(cString: cStr))
            }
        }
        return tables
    }

    static func execute(sql: String, at url: URL, readOnly: Bool) throws -> QueryExecutionResult {
        var db: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK else {
            defer { if db != nil { sqlite3_close(db) } }
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite open error"
            throw NSError(domain: "SQLiteWrapper", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        defer { sqlite3_close(db) }

        let trimmed = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return QueryExecutionResult(
                columns: [],
                rows: [],
                message: "(Empty query)",
                isError: false
            )
        }

        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, trimmed, -1, &stmt, nil)
        guard rc == SQLITE_OK else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "SQL syntax/prepare error"
            throw NSError(domain: "SQLiteWrapper", code: 2, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        defer { sqlite3_finalize(stmt) }

        let colCount = sqlite3_column_count(stmt)
        if colCount == 0 {
            let stepRC = sqlite3_step(stmt)
            if stepRC != SQLITE_DONE && stepRC != SQLITE_ROW {
                let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Execution failed"
                throw NSError(domain: "SQLiteWrapper", code: 3, userInfo: [NSLocalizedDescriptionKey: msg])
            }
            let changes = sqlite3_changes(db)
            return QueryExecutionResult(
                columns: [],
                rows: [],
                message: "Query OK. Rows affected: \(changes)",
                isError: false
            )
        }

        var headers: [String] = []
        for i in 0..<colCount {
            let name = sqlite3_column_name(stmt, i).map { String(cString: $0) } ?? "col_\(i)"
            headers.append(name)
        }

        var rows: [ResultRow] = []
        var rowIndex = 0
        while true {
            let stepRC = sqlite3_step(stmt)
            if stepRC == SQLITE_DONE {
                break
            } else if stepRC == SQLITE_ROW {
                var rowValues: [String] = []
                for i in 0..<colCount {
                    rowValues.append(columnValueString(stmt: stmt, index: i))
                }
                rows.append(ResultRow(id: rowIndex, values: rowValues))
                rowIndex += 1
            } else {
                let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Error stepping through results"
                throw NSError(domain: "SQLiteWrapper", code: 4, userInfo: [NSLocalizedDescriptionKey: msg])
            }
        }

        let summary = "Returned \(rows.count) row\(rows.count == 1 ? "" : "s") across \(headers.count) column\(headers.count == 1 ? "" : "s")."
        return QueryExecutionResult(
            columns: headers,
            rows: rows,
            message: summary,
            isError: false
        )
    }

    private static func columnValueString(stmt: OpaquePointer?, index: Int32) -> String {
        switch sqlite3_column_type(stmt, index) {
        case SQLITE_NULL:
            return "NULL"
        case SQLITE_INTEGER:
            return String(sqlite3_column_int64(stmt, index))
        case SQLITE_FLOAT:
            return String(sqlite3_column_double(stmt, index))
        case SQLITE_BLOB:
            let bytes = sqlite3_column_bytes(stmt, index)
            return "<BLOB \(bytes) bytes>"
        default:
            if let cStr = sqlite3_column_text(stmt, index) {
                return String(cString: cStr)
            }
            return ""
        }
    }
}

struct SQLQueryEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        guard let textView = scrollView.documentView as? NSTextView else {
            return scrollView
        }

        textView.delegate = context.coordinator
        textView.string = text
        textView.font = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.textContainerInset = NSSize(width: 6, height: 6)

        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? NSTextView else { return }
        if !context.coordinator.isUpdatingFromUser && textView.string != text {
            textView.string = text
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding var text: String
        var isUpdatingFromUser = false

        init(text: Binding<String>) {
            _text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            isUpdatingFromUser = true
            text = textView.string
            isUpdatingFromUser = false
        }
    }
}

struct QueryResultsTableView: View {
    let columns: [String]
    let rows: [ResultRow]

    var body: some View {
        if columns.isEmpty {
            VStack {
                Text("No tabular result set to display.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Table(rows) {
                TableColumnForEach(Array(columns.enumerated()), id: \.offset) { colIndex, columnName in
                    TableColumn(columnName) { row in
                        Text(colIndex < row.values.count ? row.values[colIndex] : "")
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }
}

private enum OutputTab: String, CaseIterable, Identifiable {
    case messages = "Messages"
    case results = "Results"

    var id: String { rawValue }
}

struct ContentView: View {
    @State private var selectedFileURL: URL?
    @State private var readOnly: Bool = true
    @State private var sqlQuery: String = "SELECT name FROM sqlite_master WHERE type='table';"
    @State private var messagesText: String = "Select a SQLite database file to begin.\n"
    @State private var resultColumns: [String] = []
    @State private var resultRows: [ResultRow] = []
    @State private var selectedTab: OutputTab = .messages
    @State private var tables: [String] = []
    @State private var statusMessage: String = "Ready"
    @State private var isShowingFilePicker: Bool = false

    var body: some View {
        HSplitView {
            // Left / Main Pane
            VStack(alignment: .leading, spacing: 10) {
                // Top Bar: Select File + Read-Only Checkbox
                HStack(spacing: 12) {
                    Button("Select File...") {
                        isShowingFilePicker = true
                    }

                    Text(selectedFileURL?.lastPathComponent ?? "No file selected")
                        .foregroundStyle(selectedFileURL == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(selectedFileURL?.path ?? "")

                    Spacer()

                    Toggle("Read-Only", isOn: $readOnly)
                        .onChange(of: readOnly) { _, _ in
                            refreshTables()
                        }
                }

                // SQL Query Input
                VStack(alignment: .leading, spacing: 4) {
                    Text("SQL Query")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    SQLQueryEditor(text: $sqlQuery)
                        .frame(minHeight: 150, maxHeight: 240)
                        .border(Color.secondary.opacity(0.35), width: 1)
                }

                // Action Buttons Row: Execute + Clear Result
                HStack(spacing: 10) {
                    Button("Execute") {
                        runQuery()
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(selectedFileURL == nil)

                    Button("Clear Result") {
                        clearOutput()
                    }

                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer()
                }

                // Split Output Tabs: Messages & Results
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Output", selection: $selectedTab) {
                        ForEach(OutputTab.allCases) { tab in
                            if tab == .results && !resultRows.isEmpty {
                                Text("Results (\(resultRows.count))").tag(tab)
                            } else {
                                Text(tab.rawValue).tag(tab)
                            }
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    Group {
                        switch selectedTab {
                        case .messages:
                            ScrollView([.horizontal, .vertical]) {
                                Text(messagesText)
                                    .font(.system(.callout, design: .monospaced))
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                    .padding(8)
                                    .textSelection(.enabled)
                            }
                            .background(Color(nsColor: .textBackgroundColor))

                        case .results:
                            QueryResultsTableView(columns: resultColumns, rows: resultRows)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .border(Color.secondary.opacity(0.35), width: 1)
                }
            }
            .padding()
            .frame(minWidth: 520, idealWidth: 680)

            // Right Side: Tables List
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Tables")
                        .font(.headline)
                    Spacer()
                    Text("\(tables.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding([.top, .horizontal])

                List(tables, id: \.self) { tableName in
                    Text(tableName)
                        .font(.system(.body, design: .monospaced))
                        .onTapGesture(count: 2) {
                            sqlQuery = "SELECT * FROM \"\(tableName.replacingOccurrences(of: "\"", with: "\"\""))\" LIMIT 100;"
                            runQuery()
                        }
                        .help("Double-click to preview rows")
                }
            }
            .frame(minWidth: 180, idealWidth: 220, maxWidth: 320)
        }
        .frame(minWidth: 740, minHeight: 520)
        .fileImporter(
            isPresented: $isShowingFilePicker,
            allowedContentTypes: [.database, .data, .item],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                selectedFileURL = url
                refreshTables()
            case .failure(let error):
                appendMessage("Error selecting file: \(error.localizedDescription)")
                statusMessage = "File selection failed."
                selectedTab = .messages
            }
        }
    }

    private func appendMessage(_ line: String) {
        if messagesText.isEmpty {
            messagesText = line
        } else {
            messagesText += "\n" + line
        }
    }

    private func clearOutput() {
        messagesText = ""
        resultColumns = []
        resultRows = []
        statusMessage = "Cleared."
    }

    private func refreshTables() {
        guard let url = selectedFileURL else {
            tables = []
            return
        }

        let didStartAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            tables = try SQLiteWrapper.listTables(at: url, readOnly: readOnly)
            let mode = readOnly ? "Read-Only" : "Read-Write"
            statusMessage = "Loaded \(tables.count) table(s) (\(mode))."
            appendMessage("[\(mode)] Loaded \(tables.count) table(s) from \(url.lastPathComponent).")
        } catch {
            tables = []
            appendMessage("Error listing tables: \(error.localizedDescription)")
            statusMessage = "Failed to read tables."
            selectedTab = .messages
        }
    }

    private func runQuery() {
        guard let url = selectedFileURL else {
            appendMessage("Please select a SQLite file first.")
            selectedTab = .messages
            return
        }

        let didStartAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let outcome = try SQLiteWrapper.execute(sql: sqlQuery, at: url, readOnly: readOnly)
            appendMessage(outcome.message)
            statusMessage = outcome.message

            if !outcome.columns.isEmpty {
                resultColumns = outcome.columns
                resultRows = outcome.rows
                selectedTab = .results
            } else {
                resultColumns = []
                resultRows = []
                selectedTab = .messages
            }

            if !readOnly {
                tables = (try? SQLiteWrapper.listTables(at: url, readOnly: readOnly)) ?? tables
            }
        } catch {
            resultColumns = []
            resultRows = []
            appendMessage("SQL Error: \(error.localizedDescription)")
            statusMessage = "Query failed."
            selectedTab = .messages
        }
    }
}
