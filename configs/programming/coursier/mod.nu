# Scala tools no package manager ships, as maven artifacts; sbt itself is pacman's (toolchains).
use std/assert
use module.nu *

const VERSION = "2.1.27"
const SHA256 = "3ca246c74dd46225cc9c1e708a06a50529aa0b554cd5bff93324bf5e6fe065a6" # released 2026-11-18
const URL = $"https://github.com/coursier/coursier/releases/download/v($VERSION)/coursier"

# standalone launchers embed their jars, so they start offline and survive a cleaned coursier cache
const TOOLS = [
    [name coordinate main];
    # 2026-09-14
    [metals org.scalameta:metals_2.13:1.6.9 null]
    # 2026-07-27
    [scalafmt org.scalameta:scalafmt-cli_2.13:3.11.5 org.scalafmt.cli.Cli]
    # 2026-11-11
    [scala-cli org.virtuslab.scala-cli:cli_3:1.19.0 scala.cli.ScalaCli]
]

const FETCH_TIMEOUT = 30min

export def link [cfg: record] {
    # coursier's own default install dir, which bootstrap does not create; nvim calls the tools by this path
    let bin = xdg data coursier bin
    let launcher = $bin | path join coursier
    assert (($launcher | path basename) not-in $TOOLS.name) "coursier: a tool named coursier overwrites its own launcher"
    (assert ($TOOLS.coordinate | all { $in =~ '^[^:]+:[^:]+:\d+(\.\d+)+$' })
        $"coursier: a tool without a pinned version: ($TOOLS.coordinate | str join ' ')")

    [
        (fetch-file $URL $SHA256 $launcher --mode 755)
        ($TOOLS | each {|t|
            let dest = $bin | path join $t.name
            let main = if $t.main == null { [] } else { [--main $t.main] }
            (exec $"coursier-bootstrap ($t.name)" [$launcher bootstrap $t.coordinate ...$main --standalone --force -o $dest]
                --creates $dest --key $t.coordinate --undo [rm -f $dest] --requires $launcher --network
                --timeout $FETCH_TIMEOUT)
        })
    ]
}
