-- mod.nu's link verb installs these; pacman-installed tools stay out: mason's bin comes first on PATH and shadows them
-- the clojure, C#, elixir, F#, haskell, kotlin, nim, php and ruby tools stay on purpose, though no project uses them yet
local packages = {
    "bash-language-server",
    "bibtex-tidy",
    "cljfmt",
    "clojure-lsp",
    "cobol-language-support",
    "csharpier",
    "css-lsp",
    "cssmodules-language-server",
    "debugpy",
    "docker-compose-language-service",
    "dockerfile-language-server",
    "elixir-ls",
    "emmet-language-server",
    "eslint-lsp",
    "fantomas",
    "fsautocomplete",
    "glsl_analyzer",
    "gofumpt",
    "goimports",
    "google-java-format",
    "gopls",
    "graphql-language-service-cli",
    "haskell-language-server",
    "hlint",
    "html-lsp",
    "hyprls",
    "intelephense",
    "java-debug-adapter",
    "jdtls",
    "jinja-lsp",
    "js-debug-adapter",
    "json-lsp",
    "kotlin-lsp",
    "ktlint",
    "lemminx",
    "lua-language-server",
    "marksman",
    "nil",
    "nimlangserver",
    "omnisharp",
    "ormolu",
    "php-cs-fixer",
    "pyright",
    "rubocop",
    "rust-analyzer",
    "slang-server",
    "sql-formatter",
    "sqruff", -- sqlls is unmaintained and crashes on load
    "svelte-language-server",
    "tailwindcss-language-server",
    "teal-language-server",
    "terraform-ls",
    "typescript-language-server",
    "typos-lsp",
    "vim-language-server",
    "vue-language-server",
    "wgsl-analyzer", -- mason package hyphenated, lspconfig server is wgsl_analyzer
    "yaml-language-server",
    "zls",
}

-- versions held back: omnisharp v2.0.0 dropped the -net6.0 assets mason's registry still names;
-- jdtls v1.64.0's url keeps v1.62.0's snapshot stamp 202610191322, which eclipse serves only for 1.63.0
-- the mason-registry release every version above resolves in, 2026-12-04; the update verb moves it to the newest a
-- week old (mod.nu UPDATE_COOLDOWN), so a hijacked tool release has that long to be caught before it installs
packages.registry = "2026-12-04-unused-public"

packages.pins = {
    jdtls = "v1.63.0",
    omnisharp = "v1.39.15",
}

return packages
