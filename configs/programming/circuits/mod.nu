# Circuits and CPUs without hardware: SimulIDE (analog, Arduino), KiCad with ngspice (schematic, board, SPICE), Logisim
# (gates up to a whole CPU), Ripes (RISC-V pipelines, step by step), and Verilog from simulation to synthesis.
export const meta = {
    packages: {
        pacman: [gtkwave iverilog kicad kicad-library ngspice ripes-bin verilator yosys]
        flatpak: {
            com.github.reds.LogisimEvolution: a34010d9a215ff74aecb3a7a7797f7d161e46fcf8e2e0d90776265610f4a3041 # 5.0.0, built 2026-12-12
            com.simulide.simulide: 736cd8ffbdfbba26bbc877b18de3cf88d1c85a89cf21824778aa7eb0285f426e # 1.1.0, built 2026-04-11
        }
    }
}
