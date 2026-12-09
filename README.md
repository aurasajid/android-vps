# Android 15 VPS (GitHub Actions + Tailscale)

Temporary cloud Android 15 (API 35) device with Google Play Store, browser GUI (noVNC), and remote ADB/`scrcpy` over Tailscale.

## Secrets Required
In your GitHub repository **Settings → Secrets and variables → Actions**:
- `TAILSCALE_AUTHKEY` (required): Reusable + Ephemeral Tailscale auth key.
- `VPS_PASSWORD` (recommended): Password for the browser GUI (defaults to `luffy@123` if unset).

## How to Connect
1. Run the **Free GitHub Android 15 VPS - GUI + Tailscale** workflow from the **Actions** tab.
2. Wait for **Display connection information** to complete.
3. With Tailscale ON on your PC or phone, open:
   `http://<TAILSCALE_IP>:6080/vnc.html?autoconnect=true&resize=scale`
4. Enter your `VPS_PASSWORD` to control Android 15 in your browser (or use `adb connect <TAILSCALE_IP>:5555` + `scrcpy`).
