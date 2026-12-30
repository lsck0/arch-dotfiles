local mason_packages = require("lib.mason_packages")

-- vscode-json-language-server knows no schema by itself: the files a project commits most
local JSON_SCHEMAS = {
    { fileMatch = { "package.json" }, url = "https://json.schemastore.org/package.json" },
    { fileMatch = { "tsconfig.json", "tsconfig.*.json" }, url = "https://json.schemastore.org/tsconfig.json" },
    { fileMatch = { "jsconfig.json", "jsconfig.*.json" }, url = "https://json.schemastore.org/jsconfig.json" },
    { fileMatch = { ".eslintrc", ".eslintrc.json" }, url = "https://json.schemastore.org/eslintrc.json" },
    { fileMatch = { ".prettierrc", ".prettierrc.json" }, url = "https://json.schemastore.org/prettierrc.json" },
    {
        fileMatch = { ".babelrc", ".babelrc.json", "babel.config.json" },
        url = "https://json.schemastore.org/babelrc.json",
    },
    { fileMatch = { "composer.json" }, url = "https://getcomposer.org/schema.json" },
    {
        fileMatch = { ".luarc.json", ".luarc.jsonc" },
        url = "https://raw.githubusercontent.com/LuaLS/vscode-lua/master/setting/schema.json",
    },
}
for _, schema in ipairs(JSON_SCHEMAS) do
    assert(vim.startswith(schema.url, "https://"), "lsp: a schema over plain http, " .. schema.url)
end

-- taplo 0.10 cannot parse its default catalog (schemastore's): no catalog, only the files named here. Not pyproject:
-- its relative $refs (hatch.json, maturin.json) send taplo's completion into a stack overflow that aborts the server
local TOML_SCHEMAS = {
    ["(^|/)Cargo\\.toml$"] = "https://json.schemastore.org/cargo.json",
    ["(^|/)\\.?rustfmt\\.toml$"] = "https://json.schemastore.org/rustfmt.json",
    ["(^|/)\\.?ruff\\.toml$"] = "https://json.schemastore.org/ruff.json",
    ["(^|/)\\.?taplo\\.toml$"] = "https://json.schemastore.org/taplo.json",
    ["(^|/)[._]?typos\\.toml$"] = "https://raw.githubusercontent.com/crate-ci/typos/master/config.schema.json",
}
for pattern, url in pairs(TOML_SCHEMAS) do
    assert(vim.startswith(url, "https://"), "lsp: a schema over plain http, " .. url)
    assert(vim.endswith(pattern, "\\.toml$"), "lsp: matches more than its toml file, " .. pattern)
end

-- a project's own prettier config, else the personal one is passed
local PRETTIER_CONFIGS = {
    ".prettierrc",
    ".prettierrc.json",
    ".prettierrc.json5",
    ".prettierrc.yaml",
    ".prettierrc.yml",
    ".prettierrc.toml",
    ".prettierrc.js",
    ".prettierrc.cjs",
    ".prettierrc.mjs",
    ".prettierrc.ts",
    "prettier.config.js",
    "prettier.config.cjs",
    "prettier.config.mjs",
    "prettier.config.ts",
}

-- the personal prettier config rewraps prose and tables: only where a project has its own config, or the dotfiles gate
-- applies the personal one
local PROJECT_FORMAT_FILETYPES = { json = true, jsonc = true, markdown = true }
-- what scripts/lib/gate.nu keeps from prettier (WALK_EXCLUDE, walk-secrets, PRETTIER_SKIP), relative to the checkout
local DOTFILES_PRETTIER_SKIP = {
    "^configs/core/wallust/config/templates/",
    "^configs/secrets/keys/",
    "^configs/secrets/state/",
    "%-lock%.json$",
    "^configs/creating/obs/config/scenes/",
    "^configs/creating/obs/config/profiles/",
    "^configs/desktop/plasma/config/kwinoutputconfig%.json$",
}
for _, pattern in ipairs(DOTFILES_PRETTIER_SKIP) do
    assert(pattern:find("^%^") or pattern:find("%$$"), "lsp: skips that name anywhere in a path, " .. pattern)
end
-- scripts/lib/gate.nu's template check: a file with @KEY@ placeholders is not yet the format its extension names
local TEMPLATE_PLACEHOLDER = "@[%a_]+@"
-- lazy writes it one entry per line and rewrites it on every update
local FORMAT_SKIP_NAMES = { ["lazy-lock.json"] = true }
-- latexindent takes seconds on a long chapter: formatted after the write, so a save never waits or times out
local FORMAT_AFTER_SAVE_FILETYPES = { plaintex = true, tex = true }
for filetype in pairs(FORMAT_AFTER_SAVE_FILETYPES) do
    assert(not PROJECT_FORMAT_FILETYPES[filetype], "lsp: prettier is quick enough before the write, " .. filetype)
end
local FORMAT_TIMEOUT_MS = 1000
-- programming/coursier's launchers for metals and scalafmt, off PATH
local COURSIER_BIN = vim.fs.dirname(vim.fn.stdpath("data")) .. "/coursier/bin/"

local function cargo_toml_mentions(root, word)
    assert(word ~= "", "cargo_toml_mentions: every Cargo.toml mentions nothing")
    local f = type(root) == "string" and io.open(root .. "/Cargo.toml")
    if not f then
        return false
    end
    local found = f:read("*a"):find(word, 1, true) ~= nil
    f:close()
    return found
end

local function project_config_find(names, dir)
    assert(dir, "project_config_find: without a dir the search starts at the cwd")
    return vim.fs.find(names, { path = dir, upward = true })[1]
end

local function is_template(bufnr)
    assert(vim.api.nvim_buf_is_loaded(bufnr), "is_template: an unloaded buffer shows no placeholder")
    return table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n"):find(TEMPLATE_PLACEHOLDER) ~= nil
end

local function dotfiles_gate_formats(bufnr, name)
    local root = vim.uv.fs_realpath(require("lib.dotfiles"))
    local path = root and vim.fs.relpath(root, vim.uv.fs_realpath(name) or name)
    if not path then
        return false
    end
    assert(
        not vim.startswith(path, "/"),
        "dotfiles_gate_formats: gate.nu's patterns take paths in the repo, not " .. path
    )
    for _, pattern in ipairs(DOTFILES_PRETTIER_SKIP) do
        if path:find(pattern) then
            return false
        end
    end
    return not is_template(bufnr)
end

return {
    {
        "folke/lazydev.nvim",
        ft = "lua",
        opts = { library = { { path = "${3rd}/luv/library", words = { "vim%.uv" } } } },
    },

    {
        "mason-org/mason.nvim",
        event = { "BufReadPre", "BufNewFile" },
        cmd = {
            "Mason",
            "MasonInstall",
            "MasonUninstall",
            "MasonUpdate",
            "MasonLog",
            "MasonToolsInstall",
            "MasonToolsInstallSync",
            "MasonToolsUpdate",
            "MasonToolsUpdateSync",
        },
        dependencies = {
            { "neovim/nvim-lspconfig" },
            { "mason-org/mason-lspconfig.nvim" },
            { "WhoIsSethDaniel/mason-tool-installer.nvim" },
            { "marilari88/twoslash-queries.nvim" },
            { "ivanjermakov/troublesum.nvim", opts = {} },
            { "Sebastian-Nielsen/better-type-hover", opts = {} },
            { "dmmulroy/ts-error-translator.nvim", opts = {} },
        },
        -- at startup, so conform and jobs before any buffer find the tools; setup skips its own prepend
        init = function()
            vim.env.PATH = vim.fn.stdpath("data") .. "/mason/bin:" .. vim.env.PATH
        end,
        config = function()
            vim.diagnostic.config({
                severity_sort = true,
                virtual_text = { prefix = "\u{25cf}", spacing = 2, source = "if_many" },
                float = { source = "if_many", header = "" },
                signs = {
                    text = {
                        [vim.diagnostic.severity.ERROR] = vim.fn.nr2char(0xea87), -- nf-cod-error
                        [vim.diagnostic.severity.WARN] = vim.fn.nr2char(0xea6c), -- nf-cod-warning
                        [vim.diagnostic.severity.INFO] = vim.fn.nr2char(0xea74), -- nf-cod-info
                        [vim.diagnostic.severity.HINT] = vim.fn.nr2char(0xea61), -- nf-cod-lightbulb
                    },
                },
            })

            require("mason").setup({
                PATH = "skip",
                registries = { "github:mason-org/mason-registry@" .. mason_packages.registry },
            })
            -- uv setenv, scoped to installs: the events fire in a fast context and :terminal keeps the system luarocks
            local registry = require("mason-registry")
            local luarocks_config = vim.fn.stdpath("config") .. "/luarocks.lua"
            assert(vim.uv.fs_stat(luarocks_config), "mason: no " .. luarocks_config .. " to build rocks with")
            assert(mason_packages.registry, "mason: an unpinned registry installs what was released today")
            for name in pairs(mason_packages.pins) do
                assert(
                    vim.tbl_contains(mason_packages, name),
                    "mason: a version for " .. name .. ", which nothing installs"
                )
            end
            local installs = 0
            local saved_config = nil
            registry:on("package:install:handle", function()
                if installs == 0 then
                    saved_config = vim.uv.os_getenv("LUAROCKS_CONFIG")
                    vim.uv.os_setenv("LUAROCKS_CONFIG", luarocks_config)
                end
                installs = installs + 1
            end)
            local function install_end()
                installs = installs - 1
                assert(installs >= 0, "mason install end without a start")
                if installs == 0 then
                    if saved_config then
                        vim.uv.os_setenv("LUAROCKS_CONFIG", saved_config)
                    else
                        vim.uv.os_unsetenv("LUAROCKS_CONFIG")
                    end
                end
            end
            registry:on("package:install:success", install_end)
            registry:on("package:install:failed", install_end)
            require("mason-tool-installer").setup({
                ensure_installed = vim.iter(ipairs(mason_packages))
                    :map(function(_, name)
                        local pin = mason_packages.pins[name]
                        return pin and { name, version = pin } or name
                    end)
                    :totable(),
                -- dot's link and update install through the headless Sync commands, never an open session
                run_on_start = false,
            })
            -- one position encoding for every server: rust-analyzer, ocamllsp and ruff pick utf-8 from the offered
            -- list while clangd, pyright and ts_ls speak utf-16, and mixed clients on one buffer guess positions
            vim.lsp.config("*", { capabilities = { general = { positionEncodings = { "utf-16" } } } })
            -- cross compilers and an unreal engine's own clang++, so their system includes are extracted; clangd runs
            -- what matches, so only dirs no project writes to
            local platformio = vim.env.PLATFORMIO_CORE_DIR or vim.fn.expand("~/.local/share/platformio")
            local query_drivers = {
                "/usr/bin/arm-none-eabi-*",
                "/usr/bin/avr-*",
                platformio .. "/packages/toolchain-*/bin/*",
            }
            for _, dir in ipairs(require("local_plugins.unreal").engine_dirs()) do
                query_drivers[#query_drivers + 1] = dir .. "/**/bin/clang++"
            end
            vim.lsp.config("clangd", {
                cmd = {
                    "clangd",
                    "--offset-encoding=utf-16",
                    "--background-index",
                    "--query-driver=" .. table.concat(query_drivers, ","),
                },
            })

            local cobol_jar = vim.fn.stdpath("data")
                .. "/mason/packages/cobol-language-support/extension/server/jar/server.jar"
            if vim.uv.fs_stat(cobol_jar) then
                vim.lsp.config("cobol_ls", { cmd = { "java", "-jar", cobol_jar } })
                vim.lsp.enable("cobol_ls")
            end

            vim.lsp.config("nushell", {
                cmd = { "nu", "--no-config-file", "-I", require("lib.dotfiles") .. "/scripts/lib", "--lsp" },
            })
            vim.lsp.enable("nushell")

            -- quickshell imports its config as qs.*: the link gate.nu gives qmllint, else qs imports are unresolved
            if vim.fn.executable("qmlls6") == 1 then
                local qml_imports = vim.fn.stdpath("cache") .. "/qmlls-imports"
                local qs_tree = require("lib.dotfiles") .. "/configs/desktop/quickshell/config"
                if vim.uv.fs_readlink(qml_imports .. "/qs") ~= qs_tree then
                    vim.fn.mkdir(qml_imports, "p")
                    vim.uv.fs_unlink(qml_imports .. "/qs")
                    vim.uv.fs_symlink(qs_tree, qml_imports .. "/qs")
                end
                vim.lsp.config("qmlls", { cmd = { "qmlls6", "-I", qml_imports } })
                vim.lsp.enable("qmlls")
            end

            -- kani projects need these cfgs and nightly, plain rust must not get them
            local function rust_extra_env(root)
                if cargo_toml_mentions(root, "kani") then
                    return { RUSTFLAGS = "--cfg kani_ra --cfg kani", RUSTUP_TOOLCHAIN = "nightly" }
                end
                return vim.empty_dict()
            end

            local rust_analyzer_before_init = vim.lsp.config.rust_analyzer.before_init
            assert(rust_analyzer_before_init, "lsp: lspconfig's rust_analyzer sets no before_init to call on")
            vim.lsp.config("rust_analyzer", {
                before_init = function(params, config)
                    local settings = config.settings["rust-analyzer"]
                    local env = rust_extra_env(config.root_dir)
                    settings.cargo.extraEnv = env
                    settings.check.extraEnv = env
                    rust_analyzer_before_init(params, config)
                end,
                settings = { ["rust-analyzer"] = { cargo = { allFeatures = true }, check = { command = "clippy" } } },
            })

            vim.lsp.config("tailwindcss", {
                filetypes = {
                    "html",
                    "css",
                    "scss",
                    "less",
                    "javascript",
                    "javascriptreact",
                    "typescript",
                    "typescriptreact",
                    "vue",
                    "svelte",
                },
                -- lspconfig's .git fallback attaches to every repo and walks its vendored trees
                root_dir = function(bufnr, on_dir)
                    local util = require("lspconfig.util")
                    local fname = vim.api.nvim_buf_get_name(bufnr)
                    local markers = {}
                    for _, base in ipairs({ "tailwind.config", "postcss.config" }) do
                        for _, ext in ipairs({ "js", "cjs", "mjs", "ts" }) do
                            table.insert(markers, base .. "." .. ext)
                        end
                    end
                    markers = util.insert_package_json(markers, "tailwindcss", fname)
                    local root = vim.fs.root(bufnr, markers)
                    if root then
                        on_dir(root)
                    end
                end,
            })

            -- only for a file that imports a css module, not every js/ts file under a package.json
            vim.lsp.config("cssmodules_ls", {
                root_dir = function(bufnr, on_dir)
                    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
                    for _, line in ipairs(lines) do
                        if line:find("%.module%.%a+['\"]") then
                            return on_dir(vim.fs.root(bufnr, { "package.json" }))
                        end
                    end
                end,
            })

            -- root at the typos config, else its allowlist is ignored; bigfiles stay out: their whole text goes to it
            local typos_roots = { ".typos.toml", "_typos.toml", "typos.toml", ".git" }
            vim.lsp.config("typos_lsp", {
                root_dir = function(bufnr, on_dir)
                    if vim.bo[bufnr].filetype == "bigfile" then
                        return
                    end
                    local root = vim.fs.root(bufnr, typos_roots)
                    if root then
                        return on_dir(root)
                    end
                    -- else lsp.start reruns the lookup a tick later, on a buffer a session load may have wiped
                    vim.schedule(function()
                        if vim.api.nvim_buf_is_valid(bufnr) then
                            on_dir(nil)
                        end
                    end)
                end,
                init_options = {
                    config = (vim.env.XDG_CONFIG_HOME or (vim.env.HOME .. "/.config")) .. "/typos/typos.toml",
                },
            })

            vim.lsp.config("taplo", {
                settings = {
                    evenBetterToml = { schema = { enabled = true, catalogs = {}, associations = TOML_SCHEMAS } },
                },
            })
            vim.lsp.config("jsonls", { settings = { json = { schemas = JSON_SCHEMAS, validate = { enable = true } } } })

            local vue_plugin = vim.fn.stdpath("data")
                .. "/mason/packages/vue-language-server/node_modules/@vue/language-server"
            -- TypeScript 7 ships no tsserver.js, so ts_ls would fall back to its bundled 6; its native `tsc --lsp` (the
            -- tsc config, which attaches only to a 7 or newer) serves those workspaces, ts_ls the rest and every vue file
            local ts_ls_root = vim.lsp.config.ts_ls.root_dir
            assert(ts_ls_root, "lsp: lspconfig's ts_ls finds no root to call on")
            local ts_ls_on_attach = vim.lsp.config.ts_ls.on_attach
            assert(ts_ls_on_attach, "lsp: a nil first entry would drop every on_attach of ts_ls")
            local function typescript_major(root)
                assert(root ~= "", "typescript_major: no root")
                local ok, pkg = pcall(function()
                    return vim.json.decode(
                        table.concat(vim.fn.readfile(root .. "/node_modules/typescript/package.json"), "\n")
                    )
                end)
                return ok and tonumber(tostring(pkg.version or ""):match("^(%d+)")) or 0
            end
            vim.lsp.config("ts_ls", {
                root_dir = function(bufnr, on_dir)
                    ts_ls_root(bufnr, function(root)
                        if vim.bo[bufnr].filetype ~= "vue" and root and typescript_major(root) >= 7 then
                            return
                        end
                        on_dir(root)
                    end)
                end,
                filetypes = { "javascript", "javascriptreact", "typescript", "typescriptreact", "vue" },
                init_options = {
                    plugins = { { name = "@vue/typescript-plugin", location = vue_plugin, languages = { "vue" } } },
                },
                on_attach = {
                    ts_ls_on_attach,
                    function(client, bufnr)
                        require("twoslash-queries").attach(client, bufnr)
                    end,
                },
            })

            -- system JDK: mise may pin an older java on PATH
            vim.lsp.config("jdtls", {
                cmd = { "jdtls", "--java-executable", "/usr/lib/jvm/default/bin/java" },
                init_options = {
                    bundles = vim.fn.glob(
                        vim.fn.stdpath("data")
                            .. "/mason/packages/java-debug-adapter/extension/server/com.microsoft.java.debug.plugin-*.jar",
                        true,
                        true
                    ),
                },
            })

            local ipython_builtins =
                { display = true, get_ipython = true, In = true, Out = true, exit = true, quit = true }
            local function drop_ipython_noise(buf, diagnostics)
                if not vim.b[buf].is_jupytext then
                    return diagnostics
                end
                return vim.tbl_filter(function(d)
                    local name = d.code == "reportUndefinedVariable" and d.message:match('"([%w_]+)"')
                    return not (name and ipython_builtins[name])
                end, diagnostics)
            end

            local publish = vim.lsp.handlers["textDocument/publishDiagnostics"]
            local pull = vim.lsp.handlers["textDocument/diagnostic"]
            assert(publish, "lsp: nvim handles no published diagnostics")
            assert(pull, "lsp: nvim handles no pulled diagnostics")
            vim.lsp.config("pyright", {
                before_init = function(params, config)
                    local root = params.rootPath or (params.rootUri and vim.uri.to_fname(params.rootUri))
                    local py = require("lib.python").find(root)
                    if py then
                        config.settings = config.settings or {}
                        config.settings.python = config.settings.python or {}
                        config.settings.python.pythonPath = py
                    end
                end,
                handlers = {
                    ["textDocument/publishDiagnostics"] = function(err, result, ctx)
                        result.diagnostics = drop_ipython_noise(vim.uri.to_buf(result.uri), result.diagnostics)
                        return publish(err, result, ctx)
                    end,
                    ["textDocument/diagnostic"] = function(err, result, ctx)
                        if result and result.items then
                            result.items = drop_ipython_noise(ctx.bufnr, result.items)
                        end
                        return pull(err, result, ctx)
                    end,
                },
            })

            -- fetches missing flake inputs itself, in place of a prompt on every open
            vim.lsp.config("nil_ls", { settings = { ["nil"] = { nix = { flake = { autoArchive = true } } } } })

            vim.lsp.config("texlab", {
                settings = {
                    texlab = {
                        build = { onSave = false, forwardSearchAfter = false },
                        chktex = { onOpenAndSave = true, onEdit = true },
                        latexindent = { modifyLineBreaks = true },
                        diagnosticsDelay = 300,
                        diagnostics = { ignoredPatterns = { "^Unused entry" } },
                    },
                },
                handlers = {
                    -- texlab takes the first didOpen before these settings, so chktex skips that file until a didSave
                    ["workspace/configuration"] = function(err, params, ctx)
                        local answer = vim.lsp.handlers["workspace/configuration"](err, params, ctx)
                        vim.schedule(function()
                            local client = vim.lsp.get_client_by_id(ctx.client_id)
                            for bufnr in pairs(client and client.attached_buffers or {}) do
                                local document = { uri = vim.uri.from_buf(bufnr) }
                                client:notify("textDocument/didSave", { textDocument = document })
                            end
                        end)
                        return answer
                    end,
                },
            })

            vim.lsp.config("bashls_pkgbuild", {
                cmd = { "bash-language-server", "start" },
                filetypes = { "pkgbuild" },
                root_markers = { "PKGBUILD" },
                settings = {
                    bashIde = { shellcheckArguments = { "--exclude=SC2034,SC2154,SC2164" } },
                },
            })
            vim.lsp.enable("bashls_pkgbuild")

            vim.lsp.enable("gdscript")

            -- project.scala and .scala-build root a scala-cli project, else metals runs each file alone;
            -- the installed scala-cli, else metals downloads its own older one
            vim.lsp.config("metals", {
                cmd = { COURSIER_BIN .. "metals" },
                root_markers = {
                    "build.sbt",
                    "build.sc",
                    { "build.gradle", "build.gradle.kts" },
                    "pom.xml",
                    { "project.scala", ".scala-build" },
                },
                settings = { metals = { scalaCliLauncher = COURSIER_BIN .. "scala-cli" } },
            })

            -- servers pacman, opam, coursier and ghcup install: mason-lspconfig enables only its own
            vim.lsp.enable({
                "clangd",
                "gleam",
                "hls",
                "metals",
                "ocamllsp",
                "ols",
                "ruff",
                "taplo",
                "texlab",
                "tinymist",
                "tsc",
            })

            -- cobol_ls excluded: mason's config would clobber the custom jar cmd
            require("mason-lspconfig").setup({ automatic_enable = { exclude = { "cobol_ls" } } })
        end,
    },

    {
        "stevearc/conform.nvim",
        event = "BufWritePre",
        cmd = { "ConformInfo", "FormatToggle" },
        config = function()
            local conform = require("conform")
            local formatters = conform.formatters
            local formatting = require("lib.dotfiles") .. "/configs/programming/formatting/"
            formatters.sortderives =
                { inherit = false, command = formatting .. "scripts/sort-derives-stdout.nu", stdin = true }
            formatters["kulala-fmt"] = { command = "kulala-fmt" }
            formatters.latexindent = { prepend_args = { "-m", "-g", "/dev/null" } }

            local function unless_project(names, args)
                assert(#args > 0, "conform: no argument to pass where the project has no config")
                return function(_, ctx)
                    return project_config_find(names, ctx.dirname) and {} or { unpack(args) }
                end
            end
            local function personal(names, flag, file)
                assert(flag:find("[=:]$"), "conform: the path would be glued to " .. flag)
                assert(
                    vim.uv.fs_stat(formatting .. "config/" .. file),
                    "conform: no config " .. file .. " in " .. formatting
                )
                return unless_project(names, { flag .. formatting .. "config/" .. file })
            end
            formatters["clang-format"] = {
                prepend_args = personal({ ".clang-format", "_clang-format" }, "--style=file:", "clang-format"),
            }
            formatters.stylua = {
                prepend_args = personal({ "stylua.toml", ".stylua.toml" }, "--config-path=", "stylua.toml"),
            }
            formatters.prettier = { prepend_args = personal(PRETTIER_CONFIGS, "--config=", "prettierrc.json") }
            -- nixfmt reads no config: the width of my style and the homelab's formatter check
            formatters.nixfmt = { prepend_args = { "--width=120" } }
            -- the personal rustfmt.toml is nightly-only; a project's own config runs on its toolchain
            local rustfmt = personal({ "rustfmt.toml", ".rustfmt.toml" }, "--config-path=", "rustfmt.toml")
            formatters.rustfmt = {
                prepend_args = function(self, ctx)
                    local args = rustfmt(self, ctx)
                    if args[1] then
                        table.insert(args, 1, "+nightly")
                    end
                    return args
                end,
            }
            local ruff = personal(function(name, path)
                if name == "ruff.toml" or name == ".ruff.toml" then
                    return true
                end
                return name == "pyproject.toml"
                    and vim.fn.readblob(path .. "/" .. name):find("[tool.ruff", 1, true) ~= nil
            end, "--config=", "ruff.toml")
            formatters.ruff_format = { prepend_args = ruff }
            formatters.ruff_organize_imports = { prepend_args = ruff }
            -- fmt rewraps lines past 120 and never joins short ones, so lists, tables and hand-broken lines survive
            formatters.fmt_text = { command = "fmt", args = { "--split-only", "--width=120", "--goal=120" } }
            -- taplo refuses a template on every save
            formatters.taplo = {
                condition = function(_, ctx)
                    return not is_template(ctx.buf)
                end,
            }
            -- scalafmt refuses to run without a config naming its version
            formatters.scalafmt = {
                command = COURSIER_BIN .. "scalafmt",
                prepend_args = personal({ ".scalafmt.conf" }, "--config=", "scalafmt.conf"),
            }
            formatters.php_cs_fixer = {
                prepend_args = unless_project({ ".php-cs-fixer.php", ".php-cs-fixer.dist.php" }, { "--rules=@PSR12" }),
            }

            local formatters_by_ft = {
                bash = { "shfmt" },
                bib = { "bibtex-tidy" },
                c = { "clang-format" },
                clojure = { "cljfmt" },
                cpp = { "clang-format" },
                cs = { "csharpier" },
                eelixir = { "mix" },
                elixir = { "mix" },
                fsharp = { "fantomas" },
                gleam = { "gleam" },
                go = { "goimports", "gofumpt" },
                haskell = { "ormolu" },
                heex = { "mix" },
                http = { "kulala-fmt" },
                java = { "google-java-format" },
                kotlin = { "ktlint" },
                lua = { "stylua" },
                nim = { "nimpretty" },
                nix = { "nixfmt" },
                ocaml = { "ocamlformat" },
                odin = { "odinfmt" },
                php = { "php_cs_fixer" },
                pkgbuild = { "shfmt" },
                plaintex = { "latexindent" },
                python = { "ruff_organize_imports", "ruff_format" },
                rest = { "kulala-fmt" },
                ruby = { "rubocop" },
                rust = function(bufnr)
                    if cargo_toml_mentions(vim.fs.root(bufnr, { "Cargo.toml" }), "leptos") then
                        return { "rustfmt", "sortderives", "leptosfmt" }
                    end
                    return { "rustfmt", "sortderives" }
                end,
                scala = { "scalafmt" },
                sh = { "shfmt" },
                sql = { "sql_formatter" },
                tex = { "latexindent" },
                text = { "fmt_text" },
                toml = { "taplo" },
                typst = { "typstyle" },
                zig = { "zigfmt" },
            }
            for _, ft in ipairs({
                "css",
                "graphql",
                "html",
                "javascript",
                "javascriptreact",
                "json",
                "jsonc",
                "markdown",
                "scss",
                "svelte",
                "typescript",
                "typescriptreact",
                "vue",
                "yaml",
            }) do
                assert(not formatters_by_ft[ft], "conform: " .. ft .. " has a formatter already")
                formatters_by_ft[ft] = { "prettier" }
            end
            for ft in pairs(PROJECT_FORMAT_FILETYPES) do
                assert(formatters_by_ft[ft], "conform: gated by a prettier config, yet nothing formats " .. ft)
            end

            ---@return "before"|"after"|nil
            local function format_when(bufnr)
                if vim.g.disable_autoformat or vim.b[bufnr].disable_autoformat then
                    return nil
                end
                local name = vim.api.nvim_buf_get_name(bufnr)
                if FORMAT_SKIP_NAMES[vim.fs.basename(name)] then
                    return nil
                end
                local ft = vim.bo[bufnr].filetype
                if
                    PROJECT_FORMAT_FILETYPES[ft]
                    and not project_config_find(PRETTIER_CONFIGS, vim.fs.dirname(name))
                    and not dotfiles_gate_formats(bufnr, name)
                then
                    return nil
                end
                return FORMAT_AFTER_SAVE_FILETYPES[ft] and "after" or "before"
            end

            conform.setup({
                formatters_by_ft = formatters_by_ft,
                format_on_save = function(bufnr)
                    local when = format_when(bufnr)
                    return when == "before" and { timeout_ms = FORMAT_TIMEOUT_MS, lsp_format = "fallback" } or nil
                end,
                format_after_save = function(bufnr)
                    return format_when(bufnr) == "after" and { lsp_format = "fallback" } or nil
                end,
            })

            vim.api.nvim_create_user_command("FormatToggle", function(o)
                if o.bang then
                    vim.b.disable_autoformat = not vim.b.disable_autoformat
                else
                    vim.g.disable_autoformat = not vim.g.disable_autoformat
                end
                vim.notify("autoformat " .. ((vim.g.disable_autoformat or vim.b.disable_autoformat) and "off" or "on"))
            end, { bang = true, desc = "Toggle format-on-save (! = buffer only)" })
        end,
    },
}
