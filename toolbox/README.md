# toolbox\ — post-build maintenance

The scripts here are not part of the build pipeline. `New-Vhdx.ps1` and `Build-Vms.ps1`
in the project root get a lab *created*; these keep it healthy afterwards.

| Script | What it does |
|--------|--------------|
| `Move-Vms.ps1` | Export Hyper-V VMs to a USB / SATA disk or NAS, reinstall the host, import them back. Handles vTPM certificates and virtual switches |
| `Convert-Vhdx.ps1` | Convert Fixed (thick) VM disks to Dynamic (thin) and compact them, to reclaim host disk space |
| `Remove-Vms.ps1` | Delete VMs and their files — force turn off, leave the failover cluster, remove from Hyper-V, delete VHD/VHDX and configuration folders |
| `New-RecoveryPartition.ps1` | Run **inside** a Windows machine: gives a C: that fills the disk the recovery partition it lacks. Grow the VM's disk by 2 GB on the host first; the script finds the free space behind C:, creates the partition there and moves WinRE onto it. C: is never shrunk. For VMs built from golds made before golds had one |
| `Enable-HotpatchReady.ps1` | Run **inside** a Windows Server 2025: turns on Virtualization-based Security, the prerequisite for Hotpatch, on a VM from a gold baked without *Hotpatch ready*. Needs Secure Boot; VBS runs from the next restart (`-Restart` does it). Hotpatch itself is then enabled in Azure Arc |
| `Repair-VmPlacement.ps1` | Find VMs whose files are not where the studio puts them and move them into place, per VM. On a failover cluster: every node's VMs, clustered ones included, each part kept on the Cluster Shared Volume it is on (`<volume>\vms`, `<volume>\vhd`), Defender exclusions set, a Balance mode that evens out the volumes, a Move mode that takes picked VMs from one volume to another, and a Nodes mode that spreads the running VMs over the nodes by live migration |
| `Set-OptionalFeatures.ps1` | Run **inside** a Windows machine: detects client, server, Server Core and Server 2025, and offers the *Recommended & optional features* of `New-Vhdx.ps1` that fit it, in the same menu. A ticked row writes into the running machine what the bake writes into a gold; an unticked row is left as it is. On a client there is one more row, *Remove built-in apps*, which takes the preinstalled Store apps listed at the top of the script's own section off for every user. One file, nothing else needed. No CIS |
| `Connect-AzureArc.sh` | Run **inside** a Linux machine, as root: detects the distro, installs the Connected Machine agent and onboards the machine to Azure Arc with a service principal. Tenant, subscription, resource group, location and the service principal are values at the top of the script. Refuses Fedora and Arch, which the agent does not support |

All of them run elevated on the Hyper-V host and use the same arrow-key console menus as
the build scripts - except `New-RecoveryPartition.ps1`, `Enable-HotpatchReady.ps1` and
`Set-OptionalFeatures.ps1`, which run elevated inside the Windows machine they change, and
`Connect-AzureArc.sh`, which runs as root inside a Linux machine. All are entirely optional.

```powershell
# From the project root
.\toolbox\Move-Vms.ps1
.\toolbox\Convert-Vhdx.ps1
.\toolbox\Remove-Vms.ps1
.\toolbox\Repair-VmPlacement.ps1
```

Logs still land in the project-wide `logs\` folder next to `Build-Vms.ps1`
(`logs\move-vms\`, `logs\convert-vhdx\`, `logs\remove-vms\`, `logs\repair-vmplacement\`), not in a second folder
under `toolbox\`.

`Convert-Vhdx.ps1` can use Sysinternals **SDelete** for its zero-free-space reclaim mode.
Drop `sdelete64.exe` in `toolbox\`, `toolbox\tools\`, the project root, or anywhere on
`PATH` — all are checked.

## Remove-Vms.ps1

**This deletes data permanently. There is no recycle bin.**

Menu: `All` (every VM on the host) or `Selected` (multi-select list). Per VM it force
turns the machine off — no graceful shutdown, it is being deleted anyway — removes the
failover cluster role if there is one, removes the VM from Hyper-V, then deletes the
disk files and the VM configuration folder. Empty parent folders are cleaned up too.

Two confirmations are required: a menu confirm, then typing `DELETE` in upper case.

Never touched:

- disks still attached to a VM that is *not* being deleted (shared VHD Sets included)
- pass-through physical disks
- differencing parents living outside the VM's own disk folder (shared gold images)
- the host default VM / VHD folders and any folder another VM still lives in

Parameters for unattended use:

```powershell
.\toolbox\Remove-Vms.ps1 -ListOnly                       # inventory only, deletes nothing
.\toolbox\Remove-Vms.ps1 -VmName srv01,srv02 -Force      # delete named VMs
.\toolbox\Remove-Vms.ps1 -All -Force                     # delete every VM
.\toolbox\Remove-Vms.ps1 -All -Force -KeepDisks          # unregister only, files stay
```

`-Force` is mandatory in parameter mode; without it the script prints what it would
delete and exits with code 1.

## Repair-VmPlacement.ps1

`Build-Vms.ps1` puts every VM in two folders named after it: the configuration (and
checkpoints) in `<VM path>\<name>\`, every disk in `<VHD path>\<name>\`, with the host's
Hyper-V defaults as the paths. This finds every VM that does not match and moves it into
place with `Move-VMStorage`. A running VM is moved live — the same live storage migration
Hyper-V Manager's "Move..." does. `-ShutDown` (or "Shut down first" in the menu) shuts it
down instead, moves it cold and starts it again: a graceful guest shutdown, never a turn
off. A VM whose shutdown integration service is not answering (no Hyper-V daemons in a
Linux guest, a boot menu, a hung guest) is then skipped, because Hyper-V would power it
off rather than shut it down; one that is not off within six minutes is skipped too.
Folders left empty behind are removed; host default folders, drive roots and a volume's
own `vms` and `vhd` never are.

Menu: `Check` (list every VM and what is out of place), `Sort` (pick the misplaced VMs,
confirm, move) and, with two shared volumes or more, `Balance` and `Move`; on a cluster with two nodes or more, `Nodes`; and always `Local`. A VM renamed to its FQDN
keeps the short folder name it was built with.

**On a failover cluster** it looks at every node that is up and sorts clustered VMs like any
other. Each part stays on the Cluster Shared Volume it is on, in two folders that are always
called the same, in lower case:

```
C:\ClusterStorage\<volume>\vms\<name>\     configuration, checkpoints, smart paging
C:\ClusterStorage\<volume>\vhd\<name>\     every disk the VM owns
```

A VM in `csv-02\VHDs\web-01` or `csv-02\Virtual Hard Disks\web-01` is out of place and
moves to `csv-02\vhd\web-01`. A folder that exists as `VMs` or `VHD` is the same folder to
Windows: it is renamed when it is empty, and reported when VMs live in it. Nothing crosses
from one volume to another unless `-VmPath` / `-VhdPath` name the one place everything
belongs, or Balance or Move is asked for. A VM on another node is moved through that node, which
needs its files on shared volumes; one with files on that node's own disks is reported,
and sorted by running the script there.

Hyper-V ends a clustered VM's move saying it could not update the cluster's configuration,
although every file moved, when the cluster's name does not resolve in DNS; the script
tells the cluster itself and checks the result. The cure is a DNS record for the cluster
name.

**Balance** spreads the VMs over the shared volumes so that each is as full, in percent, as
the others. A disk counts with the size it can grow to, not the size it has today — a
dynamic 100 GB disk holding 10 GB is 100 GB — because that is what decides whether a volume
can run full. A whole VM moves, configuration and every disk, never half of one; step by
step the move is taken that brings the volumes closest together, and between two that do
the same, the one that copies less. The plan — each volume before and after, every move,
how much is copied — is shown first, and nothing moves until it is confirmed. A move
between volumes is a real copy and takes the time and the free space of one.

**Move** (menu only) takes VMs off one shared volume by hand: pick the volume, tick the
VMs that have anything on it, pick the volume they go to — asked only when there are more
than two. Each VM moves whole, configuration and every disk, into the target's
`vms\<name>\` and `vhd\<name>\`, live unless "Shut down first" is picked. The plan and the
bytes to copy are shown before the confirm, and the target's free space is checked. VMs
with checkpoints, shared or pass-through disks are listed as staying.

**Local** (menu only) moves the VMs you tick onto this host's own disk, whole:
`C:\hyper-v\vms\<name>\` and `C:\hyper-v\vhd\<name>\`, live unless "Shut down first" is
picked, with the free space on `C:` checked first and both folders added to Defender's
exclusions. Only VMs on this host are offered — one on another node is moved by running
the script there. Unless `C:\hyper-v\vms` and `C:\hyper-v\vhd` are also the host's Hyper-V
default paths, Check lists such a VM as out of place afterwards and Sort would move it back.

**Nodes** is about which node runs a VM, not where its files are. It evens out memory,
as a share of what the node has: what its running VMs hold right now (assigned memory —
for dynamic memory what the VM has, not what it may ask for). Processors are not looked
at. Nodes of unequal size are even when each is used
to the same degree, not when each has the same number of VMs. Step by step the live
migration is taken that evens the nodes out most; between two that do the same, the one
with less memory to copy; it stops when none is worth making. Only clustered, running VMs
move, each once at most, and only to a node with the memory free. The plan — each node
before and after, every migration — is shown first, and nothing moves until it is
confirmed. A migration the cluster refuses (possible owners, a processor the target lacks,
a device that cannot migrate) is reported and the rest still run.

**Microsoft Defender** excludes Hyper-V's default paths by itself, and no others. The VM
and disk folders — every volume's `vms` and `vhd` on a cluster — are added to the path
exclusions on every node where they are missing. Check reports what is missing; Sort,
Balance and Move add it.

Left alone, and reported why: VMs with checkpoints, shared disks (VHD Sets and any disk
attached to more than one VM), pass-through disks, and differencing parents — only the
VM's own child disk moves. Balance also leaves VMs with differencing disks where they are.

```powershell
.\toolbox\Repair-VmPlacement.ps1 -ListOnly                    # report only, moves nothing
.\toolbox\Repair-VmPlacement.ps1 -VmName files-01 -Force      # sort named VMs, live
.\toolbox\Repair-VmPlacement.ps1 -VmName files-01 -Force -ShutDown   # shut down, move, start
.\toolbox\Repair-VmPlacement.ps1 -All -Force                  # sort every misplaced VM
.\toolbox\Repair-VmPlacement.ps1 -Balance -ListOnly           # the balance plan only
.\toolbox\Repair-VmPlacement.ps1 -Balance -Force              # balance the shared volumes
.\toolbox\Repair-VmPlacement.ps1 -Balance -VmName web-01,web-02 -Force   # only these may move
.\toolbox\Repair-VmPlacement.ps1 -BalanceNodes -ListOnly      # the node plan only
.\toolbox\Repair-VmPlacement.ps1 -BalanceNodes -Force         # even out the nodes, live
.\toolbox\Repair-VmPlacement.ps1 -VmPath E:\VMs -VhdPath F:\VHDs -ListOnly   # other roots
```

`-Force` is mandatory in parameter mode; without it the script prints the plan and exits
with code 1.

See the [project README](../README.md) for the full documentation of the other scripts.
