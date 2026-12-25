.pragma library

function parseQrOutput(raw) {
  console.assert(raw === undefined || raw === null || typeof raw === "string", "parseQrOutput: the script's output is no text", typeof raw)
  var lines = String(raw || "").trim().split(/\r?\n/).filter(function(line) { return line !== "" })
  var meta = { iface: "", security: "", ssid: "" }

  if (lines.length > 0 && lines[0].indexOf("meta\t") === 0) {
    var fields = lines.shift().split("\t")
    meta.iface = fields[1] || ""
    meta.security = fields[2] || ""
    meta.ssid = fields.slice(3).join("\t")
  }

  var parsed = { meta: meta, matrix: parseQrMatrix(lines) }
  console.assert(parsed.matrix.rows.length === parsed.matrix.size, "parseQrOutput: the size is not the row count", parsed.matrix.size)
  return parsed
}

function parseQrMatrix(lines) {
  console.assert(Array.isArray(lines), "parseQrMatrix: the matrix is no list of lines", typeof lines)
  if (lines.length === 0) return { rows: [], size: 0 }

  var size = lines[0].length
  if (size !== lines.length) return { rows: [], size: 0 }

  for (var i = 0; i < lines.length; i++) {
    if (lines[i].length !== size || !/^[01]+$/.test(lines[i])) return { rows: [], size: 0 }
  }

  console.assert(size > 0, "parseQrMatrix: a matrix without a module", size)
  return { rows: lines, size: size }
}
