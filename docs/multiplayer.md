# Multiplayer

GTA IV's own multiplayer works between Macs running Liberty Pro Max: the
phone's **Multiplayer > Player Match > LAN**, with all of the game's modes
(Free Mode, Deathmatch, Race, GTA Race, Cops 'n' Crooks, ...). It is the
game's system link, made to work without Games for Windows - LIVE: there is
no online matchmaking, no ranked matches and no voice chat.

Every player needs Liberty Pro Max built from this version or later; the
game folder and saves stay as they are.

## On the same network

Nothing to set up.

- **Host:** phone (Up) > **Multiplayer** > **Player Match** > **LAN** >
  **Create Match**, choose a mode, **Start Game**, **Yes**.
- **Others:** phone > **Multiplayer** > **Player Match** > **LAN** >
  **Custom Match**, **Yes**. Press Down to reach the list of matches, choose
  the host's and press Enter. In the lobby, Enter is Ready.

No ports need opening on the router. If macOS asks whether Liberty Pro Max
may find devices on the local network, allow it (or later: System Settings
> Privacy & Security > Local Network).

## Over the internet

The game finds matches with a broadcast, which does not leave your network.
With a VPN that joins the Macs into one network, such as
[Tailscale](https://tailscale.com) (free for this) or ZeroTier, a friend
elsewhere can still join:

1. Both players install Tailscale and sign in to the same tailnet (or the
   host shares their Mac with the friend from Tailscale).
2. The host opens Liberty Pro Max: the launcher's **Network** tab shows,
   under **This Mac**, an address marked VPN (the tunnel interface's
   address, often 100.x.y.z). The host gives it
   to the friend and creates a match as above.
3. The friend enters that address in **Join host** on the **Network** tab,
   clicks **Play** and joins with **Custom Match** as above.

The host leaves **Join host** empty. Several addresses or names can be
entered, separated by commas.

**Player name** on the same tab is the name other players see (15 letters at
most); empty, it comes from the Mac's name.

## If a match does not show

- Do both Macs run a build with multiplayer? An older one shows no matches
  and cannot join.
- Over the internet: is the VPN on for both? `ping 100.x.y.z` (the host's
  address) from the friend's Mac should answer.
- The game's log, `~/Library/Logs/gtaiv.log`: lines starting with `xlive:`
  show this Mac's addresses, each host searched directly, the match
  details asked from each host and each player connected.

## How it works

The game's own multiplayer code runs unchanged; the Games for Windows - LIVE
layer underneath it (x86recomp's xlive.dll) gives it real addresses, carries
its game traffic over UDP and answers the match-details queries a LIVE
service would. Details, and the settings for testing (two copies on one
Mac, a second address), are in x86recomp's
[docs/xlive-system-link.md](https://github.com/Awis13/x86recomp/blob/liberty/docs/xlive-system-link.md).

The ports, all UDP: 17185 (the game's search), 1000 (game traffic) and 21000
(match details and address checks).
