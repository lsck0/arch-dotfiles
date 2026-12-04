# gpu userspace for every vendor, plus the libraries prebuilt gui binaries (AppImages, electron) load undeclared.
export const meta = {
    packages: {
        pacman: [
            freetype2 libjpeg-turbo libpng libva libvips libxcomposite libxinerama mesa openal opencl-icd-loader
            vulkan-icd-loader
        ]
        native: [intel-media-driver libva-utils vulkan-intel vulkan-nouveau vulkan-radeon]
    }
}
