return {
    {
        "chomosuke/typst-preview.nvim",
        ft = "typst",
        version = "1.*",
        -- pacman's binaries, never the plugin's unchecked github download
        opts = { dependencies_bin = { tinymist = "tinymist", websocat = "websocat" } },
    },
}
