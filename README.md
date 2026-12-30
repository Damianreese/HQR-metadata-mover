# HQR Metadata Mover

**A free Salesforce deployment tool for Windows, from House of Quintanilla-Reese LLC.**
[quintanillareese.com](https://quintanillareese.com)

HQR Metadata Mover moves your Salesforce changes from one org to another: find what you changed, build a
package, validate it, deploy it, and roll it back if you need to. It finds the metadata Change Sets miss,
including everything an Experience Cloud site needs, and it runs on your own PC with your own Salesforce logins.

## What you get

- **Find what changed:** scan both orgs and filter by date, by who changed it, and by whether it's new to the
  target. A warning shows when someone changed the same component in the target after you.
- **Whole Experience Cloud sites in one click:** the Network, branding, CustomSite, the site bundle and config,
  navigation menus and the site's static resource. Aura and LWR sites both work.
- **Validate, Quick Deploy and Deploy,** with errors, test failures and code coverage shown as they come in.
- **Rollback:** before each deploy it saves the target's current versions, so you can put things back,
  including removing the components the deploy added.
- **Reuse packages:** deploy the same package to INT, then UAT, then production, with the results of every deploy
  kept in Package History.
- **Templates** for the kinds of changes you make often.
- **Sandbox Refresh Report:** before a sandbox is refreshed, see what was changed in it since its last refresh and
  isn't in production yet, grouped by person, and save it as a backup package to deploy back afterwards.

## Install

1. **Install the Salesforce CLI** if you don't have it:
   [developer.salesforce.com/tools/salesforcecli](https://developer.salesforce.com/tools/salesforcecli) (Windows installer).
2. **Extract the download.** Right-click the zip file, choose **Extract All**, then **Extract**.
3. Open the extracted folder and double-click **Install HQR Metadata Mover**.
4. It opens in its own window when setup finishes. Next time, use the **HQR Metadata Mover** shortcut on your
   desktop or in the Start menu.

No administrator rights are needed. It installs for your Windows account only.

### "Windows protected your PC"?

Windows shows this for new programs from small publishers that aren't code-signed yet.
Click **More info**, then **Run anyway**. HQR Metadata Mover is open source: every file is plain text
you (or your IT department) can read before running it.

### Requirements

- Windows 10 or 11
- The Salesforce CLI (`sf`)
- Google Chrome or Microsoft Edge (Edge comes with Windows) to show it in its own window
- For Aura-based Experience sites only: in **both** orgs, turn on Setup › Digital Experiences › Settings ›
  **Enable ExperienceBundle Metadata API**. LWR sites don't need this.

## Using it

The app opens on the **Start** tab: what it does, whether the Salesforce CLI is installed, and which orgs are connected.
The steps are the numbered tabs after it. The Source and Target you picked show above them on every tab. The app stays on
a tab until you click **Continue**, so there's time to read the results. In a narrow window the tabs switch to short names
(Orgs, Find, Choose…); hover over one for its full name. To fit more on a small
screen, zoom the page out with **Ctrl + minus** (**⌘ + minus** on a Mac) or Ctrl + mouse wheel, and back with **Ctrl + 0**.

1. **Connect Salesforce Orgs.** Pick the source (where you made changes) and the target. **Connect an Org…** logs in to a new one through
   the Salesforce login page. Each org is labeled Sandbox, Developer Edition or **PRODUCTION**. **Rename** gives an org a
   friendlier nickname.
2. **Find Metadata Changes.** Tick the types to look for and click **Scan Orgs**. **Extra Types** takes any other
   metadata type by its API name.
3. **Choose Components.** Tick the components to move. Narrow the list with **Filter Results**. Each row has a **Target Status**: **Not in Target**, **Source Newer**, **In Sync** or **Target Newer**. **Target Newer** means someone
   changed that component in the target after your change, and deploying would overwrite it. Under **Experience Sites
   Found**, each button adds a whole site. Add the site's flows, profiles and other pieces yourself.
4. **Build Package.** Check the selection, name the package and click **Build Package from Source**. Anything the scan didn't
   list can be added under **Add by Hand** as `Type: Name`.
5. **Validate & Deploy.** The package you just built is picked already, with its results so far for each org. The list has
   your other saved packages too.
   - **Validate** checks the deploy without changing anything. With tests, a passed validation enables **Quick Deploy**
     for 10 days.
   - **Deploy** makes the changes. Production deploys ask you to type `DEPLOY`.
   - With **Run specified tests**, **Choose Tests…** lists the target's own test classes (not managed-package ones)
     plus any in the package. Tests for the package's Apex are suggested: the package's own tests and tests named for
     one of its classes start ticked, and tests whose code uses one are listed for you to tick. Each Apex class and
     trigger in the package needs 75% coverage from the tests you pick.
   - Always validate against production before deploying there.

**Package History** lists every package you built and how each deploy went. The newest is open, and the others show their
name and results until you click one. To move a package to the next org, pick
that org as the target under Connect Salesforce Orgs, click **Use for Deploy** on the package, then Validate and Deploy. **Archive** hides
packages you won't reuse, and **Delete** removes one for good.

**When you're done,** close the window. HQR Metadata Mover stops by itself 10 minutes later, or right away if you click
**Stop Server** first. If you leave the window open, it stops after 2 hours without use: for the last 30 minutes the button
shows **Server Stopping in…**, and any click or key keeps it running. It never stops during a scan, build or deploy, and
the components you picked are kept. Deployments you started keep going in Salesforce either way. Clicking the shortcut while it's
running brings its window back to the front.

Links, such as **View in Setup**, open in your usual browser, where you're signed in to Salesforce. Connecting an org
also opens the Salesforce login page there.

### Settings

Settings are on the **Start** tab. Turn off **Show the Start page when the app opens** and that tab becomes **Settings**, moves to
the end, and the app opens on Connect Salesforce Orgs.

- **Appearance:** light, dark, or whatever Windows is set to.
- **Tabs:** on top or on the left.
- **Go to the next tab automatically** after a scan or build finishes. It's off to start with. A build with warnings always
  stays put so you can read them.
- **Stop the server when it hasn't been used for** 1, 2, 4 or 8 hours, or never.
- **Saved packages folder:** see [Your files](#your-files).

**Good to Know,** below the settings, explains the Target Status values, rollback, Experience Cloud sites and more.

### Sandbox Refresh Report

A refresh replaces everything in a sandbox with a copy of the org it was made from, usually production. The
**Sandbox Refresh Report** lists what would be lost, so you can tell the right people and save it first.

1. Under **Connect Salesforce Orgs**, pick the sandbox that's going to be refreshed as the **Source** and the org it's refreshed from as the
   **Target**. Under **Find Metadata Changes**, tick the types to check under **Metadata Types to Scan**.
2. Open the **Sandbox Refresh** tab (with a sandbox and production picked, **Skip to Sandbox Refresh**
   on Connect Salesforce Orgs goes straight there). It reads the date of the sandbox's last refresh from the Target. If it can't
   (your login there may not be allowed to see sandboxes, or the sandbox was copied from a different org), enter the
   date yourself: Setup › Sandboxes in production shows it.
3. Click **Run Report**. Each component changed in the sandbox since that date goes in one of four groups:
   - **At Risk:** not in the Target, or newer than the Target's copy, and no saved package holds this version.
   - **In a Package:** not in the Target yet, but a package in Package History holds this version: it was built from
     the sandbox, or deployed to it, after the component last changed.
   - **Unconfirmed:** the Target's copy was changed later. That's usually this change arriving there, but a separate
     change in the Target looks the same. Types the Target couldn't list are here too.
   - **Safe:** already in the Target: the same last-modified time in both orgs, or Package History shows this version
     deployed there.
   Each row also shows the component's Target Status from Choose Components (Not in Target, Source Newer, In Sync or Target Newer) and,
   under **Why**, how the two orgs' copies compare.
4. The list is grouped by who last changed each component. **Copy as Text** (for everyone, or for one person) gives
   you a message to send, and **Download CSV** gives you a spreadsheet. Both hold what's ticked under **Show**.
5. **Back Up At-Risk Components…** retrieves them from the sandbox into a package named `Refresh-Backup-…`, kept in
   Package History. Nothing is changed in either org. After the refresh, connect the sandbox again, pick it as the
   Target, click **Use for Deploy** on that package, then Validate and Deploy.

- The report compares metadata only. A refresh also replaces records and test data, users, scheduled jobs, and
  sandbox-only setup such as email deliverability, Named Credential endpoints and integration logins.
- "Last Changed By" is whoever last saved or deployed the component in the sandbox, who may not be its author.
- Managed-package components are left out.
- A scan of the same two orgs and types from Find Metadata Changes is reused. **Rescan** scans again.
- The comparison goes by last-modified dates, like Choose Components. Contents are not compared.

### Rollback

With **Back up target first** ticked (the default), every Deploy first saves the target's current versions of the
package's components. **Roll Back…** (after the deploy, and in Package History) then puts back everything that already
existed and removes what the deploy added.

- Rollback restores metadata, not data. Removing a field or object the deploy added also removes its data.
- A failed deploy changes nothing (Salesforce undoes it), so there's nothing to roll back.
- Some things can't be removed through the Metadata API, such as an Experience site's Network. If a removal fails,
  nothing is changed: remove that item by hand in Setup and roll back again.
- Production rollbacks ask you to type `ROLLBACK`.

### Experience Cloud sites

- Deploy the site's Network, CustomSite and bundle together (the site button does this). Leave `SiteDotCom` out.
- In **Metadata Types to Scan**, the Experience Cloud box starts as one checkbox, **All Experience Site Types**. It
  scans every site type except `SiteDotCom`, and the site buttons after the scan do the picking. Each site's generated
  static resource is found either way, so `StaticResource` (under Code) only needs ticking to list every static resource.
  The site buttons use the whole scan, not just what **Filter Results** shows. Warnings about site
  types that couldn't be listed go to the Activity Log, unless they leave a site's kind unknown. Click **Show Types** to
  pick the types yourself, and **Hide Types** to go back. The app remembers which you chose.
- A site is either **LWR** or **Aura**, and each kind has its own bundle: `DigitalExperienceBundle` and
  `DigitalExperienceConfig` for LWR, `ExperienceBundle` for Aura. The types are badged in the type list and each site
  button shows the kind it found. The button only adds the bundle that matches the site, tells you if it left one out,
  and never adds `SiteDotCom`. If it can't tell the kind, it says so and adds everything it matched.
- When one site's name starts with another's (Partner Portal and Partner Portal Archive), the site button gives each
  component to the site with the longer matching name.
- The CustomSite points at a generated static resource (its name contains `_sf_default_cdn_`). If it isn't in the
  package, validation fails on the CustomSite and then on the Network, branding, navigation menus and site config
  that depend on it. Scanning lists these resources whenever Network or CustomSite is ticked, so the site button adds
  them. After a build, a warning offers **Add to Package** if one is still missing.
- A navigation menu belongs to one site's Network. Don't add another site's menu to this package, or validation says
  that Network isn't found.
- If the site doesn't exist in the target yet and the deploy fails, create it there with the same name and URL first,
  then deploy again.
- A site names its site admin and guest record owner by username, and sandbox usernames differ per org. If that user
  isn't in the target, HQR Metadata Mover uses the same person under the target's naming (`…uat` instead of `…int`, or no
  suffix in production), or your own user if there's no match. Each change is listed in the Activity Log, so read it
  after validating against production.

### Good to know

- Deploys only add and update. The only removals are a rollback undoing its own deploy.
- Profiles only carry the permissions for the other components in the same package. Permission sets are usually the
  better thing to move.
- "Changed Since" uses each component's Last Modified date. A few types don't update it reliably, so untick
  **Changed Since** to see everything if something seems missing.

## Your files

Packages, rollback points, deploy history and templates are saved in `Documents\HQR Metadata Mover`. **Open Folder** under
Settings opens it.

**Change…** next to it picks a different folder. You can move everything there, or leave what you have and start with
whatever is in the new folder, such as packages from before. A move removes the old copies only after everything has
arrived, and if anything goes wrong your packages stay where they were. If the folder you pick already has other files in it, the app makes an
`HQR Metadata Mover` folder inside it. If the app opens on the
usual folder after a reinstall, pick yours again and choose to leave your packages where they are.

These are copies of your orgs' metadata, so keep them as private as the orgs
themselves. If OneDrive backs up your Documents folder, they're backed up too.

## Uninstall

Open **Settings > Apps > Installed apps**, find **HQR Metadata Mover**, and choose **Uninstall**.
Your packages in `Documents\HQR Metadata Mover` (or the folder you picked) and your Salesforce CLI logins are kept. Delete that folder too if you
don't need it.

## Privacy

Everything stays on your PC. HQR Metadata Mover has no accounts, no tracking and no data collection. It only talks to
the Salesforce orgs you connect, through your own Salesforce CLI logins. The app is served by a tiny web server that only
this PC can reach (`localhost`), protected by a key that changes every time it starts, so other websites can't use it.

## Feedback and problems

When something goes wrong, send us what you clicked, the text of the **Activity Log** (under History), and the file
`server.log` in your saved packages folder. Ideas and annoyances are just as welcome.

## For the curious

| File | What it is |
| --- | --- |
| `app\server.ps1` | The local server: runs the Salesforce CLI and the Metadata API calls (PowerShell) |
| `app\index.html` | The app page |
| `app\Launch-MetadataMover.cmd` | Starts it (used by the shortcuts) |
| `setup\install.ps1` | The installer |
| `app\uninstall.ps1` | The uninstaller |

Installed files live in `%LOCALAPPDATA%\Programs\HQR Metadata Mover`.

## License

MIT License. Free to use, share and modify; keep the copyright notice. See `LICENSE.txt`.

Not affiliated with or endorsed by Salesforce, Inc. Salesforce is a trademark of Salesforce, Inc.
Provided as is, without warranty of any kind. Validate before you deploy to production.

Copyright (c) 2026 House of Quintanilla-Reese LLC
