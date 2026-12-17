# SideTray help

## Arranging apps

In builds with tray ordering, drag an icon between other icons and release it inside the row. The order stays on this Mac. Use the left and right arrows to page through a long row. Right-click a tray icon to keep it in the menu bar.

If one app stays visible, check its row in **Apps**. Some helpers share one macOS switch. If an app could not be hidden, use **Apps → Restore Layout**. Your saved choices and other apps remain available.

## macOS says “SideTray” Not Opened

If macOS blocks SideTray with the warning that Apple could not verify the app:

1. Get the DMG from the [official release page](https://github.com/samihsoylu/side-tray/releases), open it, and drag SideTray to Applications. Open that installed copy.
2. Choose **Done** in the warning.
3. Open **System Settings → Privacy & Security**, scroll to Security, and find SideTray’s blocked-app message. Choose **Open**, then **Open Anyway**, or **Open Anyway** directly if shown.
4. Authenticate locally and confirm **Open** if prompted. Open SideTray from Applications.

The exception is offered for about an hour after an attempted launch; try opening the installed copy again if it has disappeared. These steps follow [Apple’s macOS 27 instructions](https://support.apple.com/en-gb/guide/mac-help/mh40617/27/mac/27). They apply to the unverified-app warning, not a report of known malware or a damaged app. Do not disable Gatekeeper or strip quarantine attributes.

Use **Request Access…** beside each missing permission to open its System Settings page. Enable SideTray there and approve with Touch ID or your password if asked. If SideTray is missing from either list, drag the app icon from its setup window into that list. SideTray detects approval without opening another warning or moving you to the next page. The DMG also includes **Install and Open.txt** with these instructions.

## An update asks for permissions again

Version 0.2.10 introduces a stable signing identity so future updates can retain permissions. Moving from 0.2.9 or earlier may require one final refresh, even when the existing switch looks enabled. Both permissions survived an update between two builds with the same self-signed identity in testing on macOS 27.0.1.

SideTray automatically opens **Restore access to SideTray** when it detects missing access after an update.

1. Click **Request Access…** beside the missing permission, then enable SideTray on that System Settings page.
2. If SideTray already looks enabled, remove only SideTray from the affected list with **−**, then use **+** to add `/Applications/SideTray.app` again.
3. Approve any macOS authentication locally. Choose **Quit & Reopen** if macOS asks.

SideTray checks automatically and resumes your saved layout when access is ready. Use **Retry** if SideTray can’t read menu bar settings or restart its recovery helper. If the screen says menu bar settings are unavailable, follow its status message; that does not necessarily mean a permission is missing.

Use **Show App in Finder** to locate the running app when adding it. First-time setup says **Set Up SideTray** and does not describe a previous grant.

Your app choices are retained. Apple Developer ID signing and notarization remain deferred; the stable self-signed identity does not remove the first-open warning.

## Menu bar layout paused

If the menu bar disappears during sign-in, a session change or wake, SideTray checks for its button to return. Once it’s available again, SideTray can restore the saved layout automatically. It stops after one unsuccessful return attempt to prevent flickering.

If the layout stays paused, open **Settings → Apps → Restore Layout**. Leave working permissions enabled. **Refresh Apps** updates the list of apps without restoring the layout.

## Icons did not return when quitting

If SideTray cannot restore icons, choose **Keep SideTray Open**, follow the message in Permissions, and retry. **Quit Anyway** keeps a recovery record, but icons may remain hidden until access is restored and SideTray opens again. Do not delete its recovery record.

During an update, a failed restoration cancels quitting; the updater must wait until recovery succeeds. It does not offer to bypass recovery.

## Installing updates

By default SideTray checks daily, including after wake if a check is overdue. After a verified download, a dialog shows the version and available release notes. Choose **Install and Relaunch** to update now, or **Remind Me Later** to wait 24 hours. Return and Escape also postpone the reminder. SideTray shows at most one reminder in 24 hours, even after you reopen the app.

SideTray waits during full-screen use and when it detects screen sharing. Some sharing tools may go undetected. To silence reminders and use manual checks, turn off **Download updates automatically** in **Settings → General**.

To install before the reminder returns, right-click **•••** and choose **Install and Relaunch** or open **Update Details…** to read the changes first. You can also install from **Settings → General**.

SideTray waits for your click. Quitting normally leaves the update ready for later.

## Update Ready opens Permissions instead

Versions 0.2.3 and 0.2.4 can redirect the update page while access is missing. Version 0.2.5 fixes this. To get past the older version, either restore its permissions once and use the updater, or quit SideTray normally and drag SideTray from the current release DMG to Applications, choosing Replace. Keep your saved settings and recovery files.

## An update will not download

Try **Check for Updates** again after confirming your connection. A failed signature check leaves the installed app unchanged. Do not install an archive that fails verification. Report the SideTray version, macOS version, and the displayed error; do not include passwords or unrelated personal information.

## Setup cannot finish connecting

After both permissions are granted, SideTray tries to prepare menu-bar recovery up to three times. If it still cannot connect, follow the status message and choose **Retry**. Do not remove working permission grants for a helper or layout error. Choose **Quit & Reopen** if macOS asks when enabling Full Disk Access.

Once you press **Start SideTray**, your setup choices are kept even if applying the first layout fails. SideTray leaves/restores icons visible and shows recovery in Settings; it does not send you through onboarding again.

### Recovery logs

SideTray keeps a small local diagnostic history in `~/Library/Application Support/SideTray/Diagnostics/`: `recovery.jsonl` and `recovery.previous.jsonl`. Each file is capped at 256 KiB. Routine successful visibility checks are omitted so they don’t crowd out failures. The records contain timestamps, recovery-cycle/attempt numbers, fixed reasons (such as an open popup or a missing menu-bar button), readiness flags and icon counts. They exclude app names, bundle identifiers, menu contents and raw error messages. Nothing is uploaded automatically. If a wake issue recurs, these files can help identify which check blocked recovery before you choose Retry.
