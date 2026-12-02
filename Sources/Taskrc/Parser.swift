/// The theme and holiday files TW 3.6 installs in its share directory, the last place it looks for
/// a relative include. The app doesn't know where TW is installed, and they set nothing that
/// changes tasks.
private let bundledFiles: Set = [
	"bubblegum-256.theme",
	"dark-16.theme",
	"dark-256.theme",
	"dark-blue-256.theme",
	"dark-gray-256.theme",
	"dark-gray-blue-256.theme",
	"dark-green-256.theme",
	"dark-red-256.theme",
	"dark-violets-256.theme",
	"dark-yellow-green.theme",
	"default.theme",
	"holidays.cs-CZ.rc",
	"holidays.da-DK.rc",
	"holidays.de-AT.rc",
	"holidays.de-BE.rc",
	"holidays.de-CH.rc",
	"holidays.de-DE.rc",
	"holidays.el-GR.rc",
	"holidays.en-CA.rc",
	"holidays.en-GB.rc",
	"holidays.en-NZ.rc",
	"holidays.en-US.rc",
	"holidays.es-CO.rc",
	"holidays.es-ES.rc",
	"holidays.es-US.rc",
	"holidays.fi-FI.rc",
	"holidays.fr-BE.rc",
	"holidays.fr-CA.rc",
	"holidays.fr-FR.rc",
	"holidays.hr-HR.rc",
	"holidays.hu-HU.rc",
	"holidays.is-IS.rc",
	"holidays.it-IT.rc",
	"holidays.nb-NO.rc",
	"holidays.nl-BE.rc",
	"holidays.nl-NL.rc",
	"holidays.pl-PL.rc",
	"holidays.por-PRT.rc",
	"holidays.pt-BR.rc",
	"holidays.pt-PT.rc",
	"holidays.ru-RU.rc",
	"holidays.sk-SK.rc",
	"holidays.sv-FI.rc",
	"holidays.sv-SE.rc",
	"holidays.tr-TR.rc",
	"light-16.theme",
	"light-256.theme",
	"no-color.theme",
	"solarized-dark-256.theme",
	"solarized-light-256.theme",
]

/// The directory `Configuration::parse` resolves includes against, with its trailing `/`.
private func directory(of path: String) -> String {
	guard let slash = path.lastIndex(of: "/") else {
		return ""
	}
	return String(path[...slash])
}

/// libshared's `trim` set.
private let whitespace: Set<Unicode.Scalar> = [" ", "\t", "\n", "\u{0C}", "\r"]

/// A key's value and the line that set it.
struct Entry {
	/// Nil for TW's defaults.
	var location: Taskrc.Location?
	var value: String
}

extension Unicode.Scalar {
	/// What `Path::expand` reads as part of `$NAME`.
	fileprivate var isVariableNameCharacter: Bool {
		("a" ... "z").contains(self) || ("A" ... "Z").contains(self) || ("0" ... "9").contains(self)
			|| self == "_"
	}
}

extension Taskrc.ReadError {
	func kind(path: String, unsetVariables: [String]) -> Taskrc.Problem.Kind {
		switch self {
		case .notFound: .notFound(path: path, unsetVariables: unsetVariables)
		case .unreadable: .unreadable(path: path, unsetVariables: unsetVariables)
		}
	}
}

extension Substring.UnicodeScalarView {
	/// libshared's `trim`.
	fileprivate var trimmed: Self {
		guard
			let first = firstIndex(where: { !whitespace.contains($0) }),
			let last = lastIndex(where: { !whitespace.contains($0) })
		else {
			return self[endIndex...]
		}
		return self[first ... last]
	}
}

/// libshared's `Configuration::parse`, `Path::expand` and `json::decode`, at the commit TW 3.6
/// pins.
struct Parser {
	var entries: [String: Entry] = [:]
	let environment: Taskrc.Environment
	var problems: [Taskrc.Problem] = []
	let readFile: (_ path: String) throws(Taskrc.ReadError) -> Taskrc.File

	/// Starts from TW's compiled-in defaults.
	init(
		environment: Taskrc.Environment,
		readFile: @escaping (_ path: String) throws(Taskrc.ReadError) -> Taskrc.File,
	) {
		self.environment = environment
		self.readFile = readFile
		parse(taskwarriorDefaults, file: nil)
	}

	/// Reads the file at `path` and parses it, throwing when it can't be read.
	mutating func load(
		_ path: String,
		at location: Taskrc.Location?,
		depth: Int,
	) throws(Taskrc.ReadError) {
		guard depth <= Taskrc.maximumIncludeDepth else {
			problems.append(Taskrc.Problem(.includeNestedTooDeeply(path: path), at: location))
			return
		}
		let file = try readFile(path)
		// libshared's `File::read` drops a UTF-8 BOM from the start of every file it reads.
		let contents = file.contents.unicodeScalars.first == "\u{FEFF}"
			? String(file.contents.unicodeScalars.dropFirst())
			: file.contents
		parse(contents, file: (path, file.realPath), depth: depth)
	}

	/// Parses one file's lines into `entries`, later keys winning. `file` is nil for TW's defaults.
	mutating func parse(_ contents: String, file: (path: String, realPath: String)?, depth: Int = 1) {
		// Split on scalars, since `\r\n` is one `Character`.
		let lines = contents.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
		for (index, rawLine) in lines.enumerated() {
			let line = rawLine.prefix { $0 != "#" }.trimmed
			guard !line.isEmpty else {
				continue
			}
			let location = file.map { Taskrc.Location(file: $0.path, line: index + 1) }

			if let equals = line.firstIndex(of: "=") {
				let key = String(line[..<equals].trimmed)
				let expansion = environment.expand(line[line.index(after: equals)...].trimmed)
				if !expansion.unsetVariables.isEmpty {
					problems.append(
						Taskrc.Problem(.unsetVariables(expansion.unsetVariables, key: key), at: location),
					)
				}
				entries[key] = Entry(location: location, value: decodingJSONEscapes(expansion.value))
				continue
			}

			// Anything after the first `include` anywhere in the line is the path.
			guard let include = line.firstRange(of: "include".unicodeScalars) else {
				problems.append(Taskrc.Problem(.malformedLine(String(line)), at: location))
				continue
			}
			let expansion = environment.expand(line[include.upperBound...].trimmed)
			let path = expansion.value
			let isRelative = !path.hasPrefix("/")
			// TW tries a relative path against the CWD first, which means nothing to a GUI app. The
			// defaults have no directory, which leaves only the share directory.
			let resolved = isRelative ? file.map { directory(of: $0.realPath) + path } : path
			do throws(Taskrc.ReadError) {
				guard let resolved else {
					throw .notFound
				}
				try load(resolved, at: location, depth: depth + 1)
			} catch .notFound where isRelative && bundledFiles.contains(path) {
				// Only TW's share directory is left to resolve it.
			} catch {
				problems.append(
					Taskrc.Problem(
						error.kind(path: resolved ?? path, unsetVariables: expansion.unsetVariables),
						at: location,
					),
				)
			}
		}
	}

	/// `json::decode`, which libshared runs on every value.
	private func decodingJSONEscapes(_ input: String) -> String {
		var output = String.UnicodeScalarView()
		var scalars = input.unicodeScalars[...]
		while let scalar = scalars.popFirst() {
			guard scalar == "\\" else {
				output.append(scalar)
				continue
			}
			guard let escaped = scalars.popFirst() else {
				output.append("\\")
				break
			}
			switch escaped {
			case "/", "\"", "\\": output.append(escaped)

			case "b": output.append("\u{08}")

			case "f": output.append("\u{0C}")

			case "n": output.append("\n")

			case "r": output.append("\r")

			case "t": output.append("\t")

			case "u":
				// libshared reads 4 digits, counting a non-hex one as 0, and writes nothing for U+0000
				// or when fewer than 4 are left. A lone surrogate becomes U+FFFD where it would write
				// invalid UTF-8.
				let digits = scalars.prefix(4)
				scalars = scalars.dropFirst(4)
				guard digits.count == 4 else {
					break
				}
				let codepoint = digits.reduce(0) { $0 << 4 | (UInt32(String($1), radix: 16) ?? 0) }
				if codepoint != 0 {
					output.append(Unicode.Scalar(codepoint) ?? "\u{FFFD}")
				}

			default:
				output.append("\\")
				output.append(escaped)
			}
		}
		return String(output)
	}
}

extension Taskrc.Environment {
	/// `Path::expand`: a leading `~` or `~user`, then every `$NAME`, an unset one becoming empty.
	func expand(
		_ input: Substring.UnicodeScalarView,
	) -> (value: String, unsetVariables: [String]) {
		var output = String.UnicodeScalarView()
		var unsetVariables: [String] = []
		var index = input.startIndex

		if input.first == "~" {
			let slash = input.dropFirst().firstIndex(of: "/") ?? input.endIndex
			let user = String(input[input.index(after: index) ..< slash])
			let home =
				if user.isEmpty {
					variables["HOME"] ?? ""
				} else {
					homeDirectory(user) ?? "/home/\(user)"
				}
			output.append(contentsOf: home.unicodeScalars)
			index = slash
		}

		while index < input.endIndex {
			guard input[index] == "$" else {
				output.append(input[index])
				index = input.index(after: index)
				continue
			}
			let nameStart = input.index(after: index)
			let nameEnd = input[nameStart...].firstIndex { !$0.isVariableNameCharacter } ?? input.endIndex
			index = nameEnd
			guard nameStart < nameEnd else {
				output.append("$")
				continue
			}
			let name = String(input[nameStart ..< nameEnd])
			guard let value = variables[name] else {
				unsetVariables.append(name)
				continue
			}
			output.append(contentsOf: value.unicodeScalars)
		}

		return (String(output), unsetVariables)
	}
}
