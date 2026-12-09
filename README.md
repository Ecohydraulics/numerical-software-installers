# Numerical Software Installers

This repository provides auto-installer scripts and helper files for open-source numerical modelling software (TELEMAC-MASCARET, REEF3D, Delft3D) on Debian-family Linux systems, as described on [hydro-informatics.com](https://hydro-informatics.com/get-started/install-telemac.html).

## Contents

### `debian12/`

TELEMAC-MASCARET (+ optional SALOME) installer for Debian 12 and newer Debian releases (Debian 13 trixie, LMDE 7). It builds TELEMAC v9.1.2 unless `--tag` names another version:

- `telemac_debian12_installer.sh` - installs TELEMAC and its dependencies, and optionally SALOME with MED libraries wired into TELEMAC.
- `pysource.debian12.sh` - Python source (environment activation) file for the compiled TELEMAC installation.
- `systel.debian12.cfg` - TELEMAC build configuration file for Debian 12.

### `ubuntu24-mint22/`

TELEMAC-MASCARET (+ optional SALOME) installer for Ubuntu 24.04 (noble) and Linux Mint 22, and for newer releases of them (Ubuntu 24.10 to 26.04, Linux Mint 23). It builds TELEMAC v9.1.2 unless `--tag` names another version:

- `telemac_ubuntu24_installer.sh` - installs TELEMAC and its dependencies, and optionally SALOME.
- `pysource.mint22.sh` - Python source (environment activation) file for the compiled TELEMAC installation.
- `systel.mint22.cfg` - TELEMAC build configuration file for Ubuntu 24.04 / Linux Mint 22.

### `delft3d-installer/`

- `install-delft3d-flow-native.sh` - native (non-Docker) build attempt for Delft3D-FLOW / the Delft3D 4 suite on Ubuntu or Linux Mint. Deltares officially supports Linux builds through an AlmaLinux/oneAPI container; this script tries to reproduce enough of that environment on an apt-based host. Supports options such as `--config flow2d3d`, `--tag`, `--prefix`, `--skip-oneapi-install`, and `--no-apt`.


### `OpenFOAM-installer/`

- `install.py` (Linux) and `install.ps1` (Windows through WSL2) - installer for OpenFOAM v2406, including Nils Reidar Olsen's [sediDriftFoam](https://www.pvv.ntnu.no/~nilsol/sediDriftFoam/) (see [Olsen et al. 2023](https://doi.org/10.2166/hydro.2023.309)) and [sediDriftFoam2](https://www.pvv.ntnu.no/~nilsol/sediDriftFoam2) (see [Olsen 2025](https://doi.org/10.2166/hydro.2025.059)) codes, and [BAW's stage-discharge relation](https://github.com/baw-de/HydBCsForOF) outflow condition (see also [Thorenz 2024](https://doi.org/10.3929/ethz-b-000675949)), with ParaView and VisIt 3.5.0. See [OpenFOAM-installer/README.md](OpenFOAM-installer/README.md).


### `reef3d-installer/`

- `install_reef3d.sh` - auto-installer for REEF3D and DIVEMesh on Debian-family Linux systems.

### `model-templates/`

Template files for setting up a Telemac3D simulation:

- `t3d_template.cas` - commented Telemac3D steering (case) file template.
- `flume3d_bc.bnd` - boundary condition file for a flume/canal example.
- `t3d_canal.qsl` - stage-discharge (QSL) file defining liquid boundary inflows/outflows.

### `linux-tools/`

- `rename_folders.sh` - recursively replaces spaces with dashes in file and folder names below a user-provided directory (useful because TELEMAC and many scientific tools choke on paths containing spaces).

## Usage

Make an installer executable and run it, for example:

```bash
chmod +x telemac_debian12_installer.sh
./telemac_debian12_installer.sh
```

### Newer releases

A release newer than the ones a folder is named for uses the scripts of the newest older one: Debian 13 and later the scripts in `debian12/`, Ubuntu 24.10 to 26.04 and Linux Mint 23 the scripts in `ubuntu24-mint22/`. These releases were checked against their package lists, not by a full installation. Debian 13 and Ubuntu 26.04 no longer offer ParMETIS, which the TELEMAC build does not use, so the scripts no longer install it. On Ubuntu 26.04, VisIt 3.5.0 (built for Ubuntu 24.04) needs `libxml2.so.2`, which 26.04 replaced by `libxml2.so.16`; the OpenFOAM installer adds the library of Ubuntu 24.04 (on Debian testing, of Debian 12) to VisIt's own folder, from their latest security update.

## Warning

These installer scripts are provided for informational and convenience purposes only. They may install packages, download third-party software, compile source code, create files or symbolic links, and modify user-level configuration or desktop/menu entries. Review each script before running it. Use at your own risk.

See [LICENSE](./LICENSE) and [DISCLAIMER.md](./DISCLAIMER.md).
