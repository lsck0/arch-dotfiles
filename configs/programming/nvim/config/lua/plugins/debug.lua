-- a java-debug command (main class, classpath) can take this long on a cold jdtls workspace
local JDTLS_TIMEOUT_MS = 30000

-- nvim-dap's own sign texts
local DAP_SIGNS = {
    DapBreakpoint = "B",
    DapBreakpointCondition = "C",
    DapBreakpointRejected = "R",
    DapLogPoint = "L",
    DapStopped = "\u{2192}",
}
for name, text in pairs(DAP_SIGNS) do
    assert(vim.fn.strdisplaywidth(text) <= 2, "dap: a sign has two cells, " .. name .. " needs more")
end

return {
    {
        "mfussenegger/nvim-dap",
        dependencies = { "rcarriga/nvim-dap-ui", "nvim-neotest/nvim-nio", "theHamsta/nvim-dap-virtual-text" },
        cmd = { "DapToggleBreakpoint", "DapContinue", "DapStepOver", "DapStepInto", "DapStepOut", "DapTerminate" },
        init = function()
            local tunnels = {}
            vim.api.nvim_create_user_command("DapTunnel", function(o)
                local host, port = o.fargs[1], tonumber(o.fargs[2])
                if #o.fargs < 2 or not port then
                    vim.notify("DapTunnel: usage :DapTunnel <host> <port> [remote-port]", vim.log.levels.ERROR)
                    return
                end
                if tunnels[port] then
                    vim.notify(("DapTunnel: 127.0.0.1:%d is already forwarded"):format(port), vim.log.levels.ERROR)
                    return
                end
                local remote = tonumber(o.fargs[3]) or port
                local forward = ("127.0.0.1:%d:127.0.0.1:%d"):format(port, remote)
                local stderr = {}
                local job = vim.fn.jobstart({
                    "ssh",
                    "-N",
                    "-o",
                    "BatchMode=yes",
                    "-o",
                    "StrictHostKeyChecking=accept-new",
                    "-o",
                    "ExitOnForwardFailure=yes",
                    "-L",
                    forward,
                    host,
                }, {
                    stderr_buffered = true,
                    on_stderr = function(_, data)
                        stderr = data
                    end,
                    on_exit = function(_, code)
                        tunnels[port] = nil
                        vim.notify(
                            ("DapTunnel %s:%s closed (%d) %s"):format(host, port, code, table.concat(stderr, " ")),
                            code == 0 and vim.log.levels.INFO or vim.log.levels.WARN
                        )
                    end,
                })
                if job <= 0 then
                    vim.notify(("DapTunnel: ssh failed to start (%d)"):format(job), vim.log.levels.ERROR)
                    return
                end
                tunnels[port] = job
                vim.notify(("DapTunnel 127.0.0.1:%d -> %s"):format(port, host))
            end, { nargs = "+", desc = "SSH port forward for remote debugging" })
            vim.api.nvim_create_user_command("DapTunnelStop", function()
                for _, job in pairs(tunnels) do
                    assert(job > 0, "DapTunnelStop: 0 names no job, yet it is kept as a tunnel")
                    vim.fn.jobstop(job)
                end
            end, { desc = "Stop all DapTunnel forwards" })
        end,
        config = function()
            require("nvim-dap-virtual-text").setup()
            local dap, dapui = require("dap"), require("dapui")
            local pick_process = require("dap.utils").pick_process

            -- texthl in the colorscheme's Dap groups (colors/wal.lua), the stopped line in debugPC
            for name, text in pairs(DAP_SIGNS) do
                vim.fn.sign_define(name, {
                    text = text,
                    texthl = name,
                    linehl = name == "DapStopped" and "debugPC" or nil,
                    numhl = name == "DapStopped" and name or nil,
                })
            end

            dapui.setup({
                layouts = {
                    {
                        position = "left",
                        size = 40,
                        elements = {
                            { id = "breakpoints", size = 0.25 },
                            { id = "scopes", size = 0.50 },
                            { id = "watches", size = 0.25 },
                        },
                    },
                    { position = "bottom", size = 10, elements = { { id = "repl", size = 1.0 } } },
                },
            })

            dap.listeners.after.event_initialized["dapui_config"] = function()
                dapui.open()
            end

            -- js-debug runs child sessions; close only when the last one ends
            local function close_ui()
                if vim.tbl_count(dap.sessions()) <= 1 then
                    dapui.close()
                end
            end

            dap.listeners.before.event_terminated["dapui_config"] = close_ui
            dap.listeners.before.event_exited["dapui_config"] = close_ui

            dap.providers.configs["fallback"] = function(bufnr)
                if dap.configurations[vim.bo[bufnr].filetype] then
                    return {}
                end

                local all, seen = {}, {}

                for _, configs in pairs(dap.configurations) do
                    for _, c in ipairs(configs) do
                        if not seen[c] then
                            seen[c] = true
                            table.insert(all, c)
                        end
                    end
                end

                return all
            end

            local function input_port(default)
                assert(tonumber(default), "dap: the default port is no number, " .. default)
                return function()
                    return tonumber(vim.fn.input("Port: ", default))
                end
            end
            -- the cwd at launch, not at load: a project switch tcds
            local function input_path(prompt)
                assert(prompt:find(": $"), "dap: the path would run into the prompt " .. prompt)
                return function()
                    return vim.fn.input(prompt, vim.fn.getcwd() .. "/", "file")
                end
            end

            dap.adapters.gdb = {
                type = "executable",
                command = "gdb",
                args = { "--interpreter=dap", "--eval-command", "set print pretty on" },
            }

            dap.adapters.codelldb = {
                type = "server",
                port = "${port}",
                executable = {
                    command = "codelldb",
                    args = { "--port", "${port}" },
                },
            }

            -- no pid attach: yama's ptrace_scope 1 fails it with EPERM; use a gdbserver started on the program
            local native_attach = {
                {
                    name = "Attach to gdbserver (remote)",
                    type = "gdb",
                    request = "attach",
                    target = function()
                        return "127.0.0.1:" .. vim.fn.input("Port: ", "2345")
                    end,
                    program = input_path("Local binary (symbols): "),
                    cwd = "${workspaceFolder}",
                },
            }

            dap.configurations.c = vim.list_extend({
                {
                    name = "Launch (gdb)",
                    type = "gdb",
                    request = "launch",
                    program = input_path("Path to executable: "),
                    cwd = "${workspaceFolder}",
                    stopAtBeginningOfMainSubprogram = true,
                },
            }, native_attach)
            for _, ft in ipairs({ "cpp", "asm", "nim", "odin", "zig" }) do
                assert(not dap.configurations[ft], "dap: " .. ft .. " has configurations this would drop")
                dap.configurations[ft] = dap.configurations.c
            end

            -- runs in dap's coroutine; the binary comes from cargo's artifact list (workspace members, target-dir)
            local function cargo_build_binary()
                local co = coroutine.running()
                assert(co, "cargo_build_binary: waits by yielding, so it runs in dap's coroutine")
                local progress = { id = "dap_cargo_build", title = "dap" }
                vim.notify("cargo build", vim.log.levels.INFO, progress)
                vim.system(
                    { "cargo", "build", "--message-format=json-render-diagnostics" },
                    { text = true },
                    function(res)
                        vim.schedule(function()
                            coroutine.resume(co, res)
                        end)
                    end
                )
                local build = coroutine.yield()
                assert(build, "cargo_build_binary: resumed by something other than cargo's exit")
                if build.code ~= 0 then
                    vim.notify("cargo build failed:\n" .. build.stderr, vim.log.levels.ERROR, progress)
                    return dap.ABORT
                end
                local binaries = {}
                for line in build.stdout:gmatch("[^\n]+") do
                    local msg = vim.json.decode(line, { luanil = { object = true } })
                    if
                        msg.reason == "compiler-artifact"
                        and msg.executable
                        and vim.tbl_contains(msg.target.kind, "bin")
                    then
                        table.insert(binaries, msg.executable)
                    end
                end
                if #binaries == 0 then
                    vim.notify("cargo build: no binary target", vim.log.levels.ERROR, progress)
                    return dap.ABORT
                end
                vim.notify("cargo build done", vim.log.levels.INFO, progress)
                if #binaries == 1 then
                    return binaries[1]
                end
                vim.ui.select(binaries, {
                    prompt = "Binary: ",
                    format_item = function(path)
                        return vim.fn.fnamemodify(path, ":~:.")
                    end,
                }, function(path)
                    -- a picker may answer before the yield below
                    vim.schedule(function()
                        coroutine.resume(co, path)
                    end)
                end)
                return coroutine.yield() or dap.ABORT
            end

            dap.configurations.rust = vim.list_extend({
                {
                    name = "Launch (codelldb)",
                    type = "codelldb",
                    request = "launch",
                    program = cargo_build_binary,
                    cwd = "${workspaceFolder}",
                },
            }, native_attach)

            local debugpy_python = vim.fn.stdpath("data") .. "/mason/packages/debugpy/venv/bin/python"
            dap.adapters.python = function(cb, config)
                if config.request == "attach" and config.connect then
                    cb({ type = "server", host = config.connect.host, port = config.connect.port })
                else
                    cb({
                        type = "executable",
                        command = debugpy_python,
                        args = { "-m", "debugpy.adapter" },
                        options = { source_filetype = "python" },
                    })
                end
            end

            local function project_python()
                return require("lib.python").find(vim.fn.getcwd()) or vim.fn.exepath("python3")
            end

            dap.configurations.python = {
                {
                    name = "Launch file",
                    type = "python",
                    request = "launch",
                    program = "${file}",
                    cwd = "${workspaceFolder}",
                    pythonPath = project_python,
                },
                {
                    name = "Attach to debugpy port (remote)",
                    type = "python",
                    request = "attach",
                    connect = function()
                        return { host = "127.0.0.1", port = input_port("5678")() }
                    end,
                    pathMappings = function()
                        return { { localRoot = vim.fn.getcwd(), remoteRoot = vim.fn.input("Remote root: ", "/") } }
                    end,
                    justMyCode = false,
                },
            }

            local function jdtls_command(command, arguments)
                assert(vim.startswith(command, "vscode.java."), "jdtls_command: java-debug has no " .. command)
                local client = vim.lsp.get_clients({ name = "jdtls" })[1]
                assert(client, "jdtls not running, open a .java file first")
                local request = { command = command, arguments = arguments }
                local res = client:request_sync("workspace/executeCommand", request, JDTLS_TIMEOUT_MS)
                assert(res and not res.err, command .. " failed: " .. vim.inspect(res and res.err))
                return res.result
            end

            dap.adapters.java = function(cb)
                cb({
                    type = "server",
                    host = "127.0.0.1",
                    port = jdtls_command("vscode.java.startDebugSession"),
                    enrich_config = function(config, on_config)
                        if config.request ~= "launch" or config.mainClass then
                            return on_config(config)
                        end
                        vim.ui.select(jdtls_command("vscode.java.resolveMainClass") or {}, {
                            prompt = "Main class: ",
                            format_item = function(m)
                                return m.mainClass
                            end,
                        }, function(m)
                            if not m then
                                return
                            end
                            local args = { m.mainClass, m.projectName }
                            local paths = jdtls_command("vscode.java.resolveClasspath", args)
                            on_config(vim.tbl_extend("force", config, {
                                mainClass = m.mainClass,
                                projectName = m.projectName,
                                modulePaths = paths[1],
                                classPaths = paths[2],
                                javaExec = jdtls_command("vscode.java.resolveJavaExecutable", args),
                            }))
                        end)
                    end,
                })
            end

            dap.configurations.java = {
                { name = "Launch main class", type = "java", request = "launch", cwd = "${workspaceFolder}" },
                {
                    name = "Attach to JDWP port (remote)",
                    type = "java",
                    request = "attach",
                    hostName = "127.0.0.1",
                    port = input_port("5005"),
                },
            }

            dap.adapters.mix_task = {
                type = "executable",
                command = vim.fn.stdpath("data") .. "/mason/bin/elixir-ls-debugger",
            }
            dap.configurations.elixir = {
                {
                    name = "mix test",
                    type = "mix_task",
                    request = "launch",
                    task = "test",
                    taskArgs = { "--trace" },
                    startApps = true,
                    projectDir = "${workspaceFolder}",
                    requireFiles = { "test/**/test_helper.exs", "test/**/*_test.exs" },
                },
                {
                    name = "mix run",
                    type = "mix_task",
                    request = "launch",
                    task = "run",
                    projectDir = "${workspaceFolder}",
                },
            }

            local js_debug_server = vim.fn.stdpath("data")
                .. "/mason/packages/js-debug-adapter/js-debug/src/dapDebugServer.js"
            dap.adapters["pwa-node"] = {
                type = "server",
                host = "127.0.0.1",
                port = "${port}",
                executable = { command = "node", args = { js_debug_server, "${port}", "127.0.0.1" } },
            }

            -- the types .vscode/launch.json names; js-debug serves node only under its own pwa-node type
            dap.adapters.debugpy = dap.adapters.python
            dap.adapters.lldb = dap.adapters.codelldb
            dap.adapters.node = vim.tbl_extend("force", dap.adapters["pwa-node"], {
                enrich_config = function(config, on_config)
                    on_config(vim.tbl_extend("force", config, { type = "pwa-node" }))
                end,
            })

            dap.configurations.javascript = {
                {
                    name = "Launch file",
                    type = "pwa-node",
                    request = "launch",
                    program = "${file}",
                    cwd = "${workspaceFolder}",
                    console = "integratedTerminal",
                    skipFiles = { "<node_internals>/**", "node_modules/**" },
                },
                {
                    name = "Attach to node process",
                    type = "pwa-node",
                    request = "attach",
                    processId = pick_process,
                    cwd = "${workspaceFolder}",
                },
                {
                    name = "Attach to inspector port (remote)",
                    type = "pwa-node",
                    request = "attach",
                    address = "127.0.0.1",
                    port = input_port("9229"),
                    localRoot = "${workspaceFolder}",
                    remoteRoot = function()
                        return vim.fn.input("Remote root: ", "/opt/")
                    end,
                    cwd = "${workspaceFolder}",
                    sourceMaps = true,
                    skipFiles = { "<node_internals>/**", "node_modules/**" },
                },
            }
            for _, ft in ipairs({ "typescript", "javascriptreact", "typescriptreact" }) do
                assert(not dap.configurations[ft], "dap: " .. ft .. " has configurations this would drop")
                dap.configurations[ft] = dap.configurations.javascript
            end
            for _, ft in ipairs({ "c", "rust", "python", "java", "elixir", "javascript" }) do
                for _, config in ipairs(dap.configurations[ft]) do
                    assert(dap.adapters[config.type], ("dap: %s has no adapter %s"):format(ft, config.type))
                    assert(
                        config.request == "launch" or config.request == "attach",
                        ("dap: '%s' neither launches nor attaches"):format(config.name)
                    )
                end
            end
        end,
    },

    { "leoluz/nvim-dap-go", ft = "go", dependencies = { "mfussenegger/nvim-dap" }, main = "dap-go", opts = {} },
}
