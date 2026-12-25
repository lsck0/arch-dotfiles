use module.nu *

export const meta = {packages: {pacman: [lazysql libpqxx postgresql postgresql-libs sqlite sqlitebrowser]}}

const VERSION = "1.2.0"
const SHA256 = "19c2c66f9dcd77510ab36c203ea8c0f5d19eb0c99a65e07e9a80a335be76409a" # released 2026-12-04
const URL = $"https://github.com/pgEdge/pgedge-postgres-mcp/releases/download/v($VERSION)/pgedge-postgres-mcp-server_($VERSION)_linux_x86_64.tar.gz"
const BINARY = "pgedge-postgres-mcp"
const DATA = "/var/lib/postgres/data"

export def system [cfg: record] {
    let admins = group-members wheel | where $it =~ '^[a-z_][a-z0-9_-]*$'
    let init = ($"cd / && install -d -o postgres -g postgres -m 700 ($DATA) && runuser -u postgres -- initdb -D ($DATA)"
        + " --encoding=UTF8 --locale=C.UTF-8 --auth-local=peer --auth-host=scram-sha-256 > /dev/null")

    [
        (exec initdb [sh -c $init] --creates ($DATA | path join PG_VERSION))
        (unit-enable postgresql.service --now)
        ($admins | each {|admin| step role-ensure $admin })
    ]
}

def sql [query: string]: nothing -> string {
    # postgres cannot read the module dir
    cd /

    if (unit-active postgresql) {
        ^runuser -u postgres -- psql -XqtA -v ON_ERROR_STOP=1 -c $query
    } else {
        $query | ^runuser -u postgres -- postgres --single -c log_checkpoints=off -D $DATA postgres
    }
}

export def role-ensure [admin: string]: nothing -> nothing {
    let missing = {|table, column| not (sql $"SELECT 'yes' FROM ($table) WHERE ($column) = '($admin)'" | str contains yes) }
    if (do $missing pg_roles rolname) { sql $"CREATE ROLE \"($admin)\" LOGIN CREATEDB" | ignore }
    if (do $missing pg_database datname) { sql $"CREATE DATABASE \"($admin)\" OWNER \"($admin)\"" | ignore }
}

export def link [cfg: record] {
    if not (command-exists postgres) { return (shell-aliases postgres) }
    let root = xdg data pgedge-postgres-mcp
    let old = if ($root | path exists) { ls $root | where type == dir and ($it.name | path basename) != $VERSION | get name } else { [] }

    [
        (fetch-file $URL $SHA256 ($root | path join $VERSION $BINARY) --mode 755 --extract $BINARY)
        # only once the pinned binary landed: an offline or failed fetch keeps the old server
        ($old | each {|dir| exec $"drop ($dir)" [rm -rf $dir] --requires ($root | path join $VERSION $BINARY) })
        (mcp-command postgres-mcp scripts/postgres-mcp.nu)
        (shell-aliases postgres)
    ]
}
