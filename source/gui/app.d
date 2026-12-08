module guiapp;

import app_essentials;
import dlangui;
import dlangui.dialogs.dialog;
import std.conv : to;
import std.format : format;
import std.file : mkdirRecurse, tempDir;
import std.path : buildPath;
import std.process : browse;
import std.uuid : randomUUID;

import thumbelina;

mixin APP_ENTRY_POINT;

extern (C) int UIAppMain(string[] args)
{
    auto window = Platform.instance.createWindow(
            appName ~ " " ~ appVersion, null, WindowFlag.Resizable, 960, 720);
    window.mainWidget = new MainFrame();
    window.show();
    return Platform.instance.enterMessageLoop();
}

final class MainFrame : VerticalLayout
{
    ComboBox _diskBox;
    ComboBox _modeBox;
    EditLine _labelEdit;
    EditLine _exfatEdit;
    EditBox _planBox;
    TextWidget _status;
    DiskInfo[] _disks;
    AppEssentials _essentials;

    AppEssentials ensureEssentials()
    {
        if (_essentials !is null)
            return _essentials;
        BuildInfo info;
        info.appId = "thumbelina";
        info.appName = appName;
        info.appVersion = appVersion;
        info.buildId = appBuildId;
        info.toolkit = "D + dlangui";
        info.repoSlug = orgName ~ "/" ~ appSlug;
        info.issuesUrl = issuesUrl;
        _essentials = new AppEssentials(info, false);
        _essentials.daemonStatusProvider = () {
            return format("disks=%d", _disks.length);
        };
        _essentials.onRequestQuit = () {
            if (window !is null)
                window.close();
        };
        return _essentials;
    }

    this()
    {
        super("main");
        layoutWidth = FILL_PARENT;
        layoutHeight = FILL_PARENT;
        padding = Rect(16, 16, 16, 16);

        addChild(new TextWidget(null,
                "Format USB sticks for live ISOs, thin Btrfs installs, or both."d));
        addChild(new TextWidget(null,
                "Every mode gets a branded Windows-visible exFAT volume (README, version, docs, tools)."d));

        auto rowDisk = new HorizontalLayout();
        rowDisk.addChild(new TextWidget(null, "Disk:"d));
        _diskBox = new ComboBox("disk");
        _diskBox.layoutWidth = FILL_PARENT;
        rowDisk.addChild(_diskBox);
        auto refresh = new Button("refresh", "Refresh"d);
        refresh.click = &onRefresh;
        rowDisk.addChild(refresh);
        addChild(rowDisk);

        auto rowMode = new HorizontalLayout();
        rowMode.addChild(new TextWidget(null, "Mode:"d));
        _modeBox = new ComboBox("mode", ["Live ISOs"d, "Installed OSes"d, "Both"d]);
        _modeBox.selectedItemIndex = 0;
        _modeBox.layoutWidth = FILL_PARENT;
        rowMode.addChild(_modeBox);
        addChild(rowMode);

        auto rowLabel = new HorizontalLayout();
        rowLabel.addChild(new TextWidget(null, "Volume label:"d));
        _labelEdit = new EditLine("label", appName.to!dstring);
        _labelEdit.layoutWidth = FILL_PARENT;
        rowLabel.addChild(_labelEdit);
        addChild(rowLabel);

        auto rowExfat = new HorizontalLayout();
        rowExfat.addChild(new TextWidget(null, "Both-mode exFAT GiB:"d));
        _exfatEdit = new EditLine("exfat", "32"d);
        _exfatEdit.layoutWidth = FILL_PARENT;
        rowExfat.addChild(_exfatEdit);
        addChild(rowExfat);

        auto rowBtns = new HorizontalLayout();
        addBtn(rowBtns, "plan", "Preview plan", &onPlan);
        addBtn(rowBtns, "format", "Format", &onFormat);
        addBtn(rowBtns, "helper", "Linux helper script", &onHelper);
        addBtn(rowBtns, "updates", "Settings — Updates & Diagnostics", &onUpdatesDiagnostics);
        addChild(rowBtns);

        _planBox = new EditBox("planBox", ""d);
        _planBox.layoutWidth = FILL_PARENT;
        _planBox.layoutHeight = FILL_PARENT;
        _planBox.readOnly = true;
        addChild(_planBox);

        _status = new TextWidget("status", "Ready."d);
        addChild(_status);
        reloadDisks();
    }

    void addBtn(HorizontalLayout row, string id, string label, bool delegate(Widget) handler)
    {
        auto b = new Button(id, label.to!dstring);
        b.click = handler;
        row.addChild(b);
    }

    bool onRefresh(Widget src)
    {
        reloadDisks();
        _status.text = "Disk list refreshed."d;
        return true;
    }

    void reloadDisks()
    {
        _disks = new HostDiskEnumerator().listDisks();
        dstring[] items;
        foreach (d; _disks)
            items ~= describeDisk(d).to!dstring;
        if (!items.length)
            items ~= "(no disks found)"d;
        _diskBox.items = items;
        _diskBox.selectedItemIndex = 0;
    }

    DriveMode selectedMode()
    {
        switch (_modeBox.selectedItemIndex)
        {
        case 1:
            return DriveMode.installed;
        case 2:
            return DriveMode.both;
        default:
            return DriveMode.liveIso;
        }
    }

    FormatPlan currentPlan(bool confirm)
    {
        DiskInfo disk;
        if (_disks.length && _diskBox.selectedItemIndex >= 0
                && _diskBox.selectedItemIndex < cast(int) _disks.length)
            disk = _disks[_diskBox.selectedItemIndex];
        else
        {
            disk.id = "none";
            disk.devicePath = "";
            disk.sizeBytes = 64UL * 1024 * 1024 * 1024;
            disk.removable = true;
        }

        LayoutOptions opts;
        opts.volumeLabel = _labelEdit.text.to!string;
        try
            opts.bothExfatBytes = cast(ulong)(_exfatEdit.text.to!string.to!double * 1024 * 1024 * 1024);
        catch (Exception)
            opts.bothExfatBytes = defaultBothExfatBytes;

        FormatRequest req;
        req.disk = disk;
        req.mode = selectedMode();
        req.layoutOptions = opts;
        req.confirmDestructive = confirm;
        return buildFormatPlan(req);
    }

    bool onPlan(Widget src)
    {
        auto plan = currentPlan(false);
        _planBox.text = describeFormatPlan(plan).to!dstring;
        _status.text = "Dry-run plan generated."d;
        return true;
    }

    bool onFormat(Widget src)
    {
        auto plan = currentPlan(true);
        _planBox.text = describeFormatPlan(plan).to!dstring;
        auto result = executeFormat(plan);
        _planBox.text = (_planBox.text.to!string ~ "\n\n" ~ result.message).to!dstring;
        _status.text = (result.success ? "Format succeeded." : "Format failed — see plan output.").to!dstring;
        window.showMessageBox(result.success ? "Format"d : "Format failed"d, result.message.to!dstring);
        return true;
    }

    bool onHelper(Widget src)
    {
        auto plan = currentPlan(true);
        auto dir = buildPath(tempDir, "tmb-helper-" ~ randomUUID().toString());
        mkdirRecurse(dir);
        FormatExecuteOptions opts;
        opts.instanceId = randomUUID().toString();
        auto script = writeLinuxFormatHelper(dir, plan, opts);
        auto msg = "Wrote helper to:\n" ~ dir ~ "\n" ~ script;
        _planBox.text = msg.to!dstring;
        _status.text = "Linux helper script written."d;
        window.showMessageBox("Helper script"d, msg.to!dstring);
        return true;
    }

    bool onUpdatesDiagnostics(Widget src)
    {
        if (window is null)
            return true;
        auto mgr = ensureEssentials();
        auto dlg = new Dialog(
            UIString.fromRaw("Settings — Updates & Diagnostics"d),
            window,
            DialogFlag.Modal | DialogFlag.Resizable,
            660,
            540
        );

        auto scroll = new ScrollWidget("tb_updates_scroll");
        scroll.layoutWidth(FILL_PARENT).layoutHeight(FILL_PARENT);
        auto col = new VerticalLayout("tb_updates_col");
        col.layoutWidth(FILL_PARENT).padding(12);

        auto snap = mgr.snapshot();

        auto h1 = new TextWidget(null, "Version & Updates"d);
        h1.fontSize(15).fontWeight(700).margins(Rect(0, 4, 0, 6));
        col.addChild(h1);

        col.addChild(new TextWidget(
            null,
            to!dstring("v" ~ snap.currentVersion ~ "  |  build " ~ snap.buildId ~ "  |  channel: " ~ snap.installChannel)
        ).fontSize(11).fontWeight(600).margins(Rect(0, 0, 0, 4)));

        auto statusTxt = new TextWidget(null, to!dstring(snap.statusMessage));
        statusTxt.fontSize(10).margins(Rect(0, 0, 0, 6));
        col.addChild(statusTxt);

        auto updBtns = new HorizontalLayout();
        updBtns.margins(Rect(0, 0, 0, 8));
        auto checkBtn = new Button(null, "Check for updates"d);
        auto instBtn = new Button(null, "Install update & restart"d);
        instBtn.enabled = snap.canApply;
        checkBtn.click = delegate(Widget) {
            auto next = mgr.checkForUpdates();
            statusTxt.text = to!dstring(next.statusMessage);
            instBtn.enabled = next.canApply;
            return true;
        };
        instBtn.click = delegate(Widget) {
            auto next = mgr.installUpdate();
            statusTxt.text = to!dstring(next.statusMessage);
            return true;
        };
        updBtns.addChild(checkBtn);
        updBtns.addChild(instBtn);
        if (snap.releaseNotesUrl.length)
        {
            auto relUrl = snap.releaseNotesUrl;
            auto relBtn = new Button(null, "View release"d);
            relBtn.click = delegate(Widget) { browse(relUrl); return true; };
            updBtns.addChild(relBtn);
        }
        col.addChild(updBtns);

        auto autoCb = new CheckBox(null, "Check for updates automatically on startup"d);
        autoCb.checked = snap.autoCheckEnabled;
        autoCb.click = delegate(Widget w) { mgr.setAutoCheck((cast(CheckBox) w).checked); return true; };
        autoCb.margins(Rect(0, 0, 0, 12));
        col.addChild(autoCb);

        auto h2 = new TextWidget(null, "Debug Information"d);
        h2.fontSize(15).fontWeight(700).margins(Rect(0, 6, 0, 6));
        col.addChild(h2);

        auto preview = new EditBox(null, to!dstring(snap.debugReportMarkdown));
        preview.readOnly = true;
        preview.layoutWidth(FILL_PARENT).minHeight(140).maxHeight(200).margins(Rect(0, 0, 0, 8));
        col.addChild(preview);

        auto feedbackLbl = new TextWidget(null, ""d);
        feedbackLbl.fontSize(10);

        auto dbgBtns = new HorizontalLayout();
        dbgBtns.margins(Rect(0, 0, 0, 12));
        auto copyBtn = new Button(null, "Copy debug info"d);
        copyBtn.click = delegate(Widget) {
            const ok = mgr.copyDebugInfo();
            feedbackLbl.text = ok ? "Copied debug info to clipboard."d : "Clipboard copy failed."d;
            return true;
        };
        auto expBtn = new Button(null, "Export debug dump..."d);
        expBtn.click = delegate(Widget) {
            auto path = mgr.exportDebugDumpFile();
            feedbackLbl.text = to!dstring("Exported: " ~ path);
            return true;
        };
        dbgBtns.addChild(copyBtn);
        dbgBtns.addChild(expBtn);
        dbgBtns.addChild(feedbackLbl);
        col.addChild(dbgBtns);

        auto h3 = new TextWidget(null, "Application Logs"d);
        h3.fontSize(15).fontWeight(700).margins(Rect(0, 6, 0, 6));
        col.addChild(h3);

        col.addChild(new TextWidget(null, to!dstring("Active log file: " ~ snap.logFilePath)).fontSize(10));
        col.addChild(new TextWidget(null, to!dstring("Logs folder: " ~ snap.logsDir)).fontSize(10).margins(Rect(0, 0, 0, 8)));

        auto logBtns = new HorizontalLayout();
        logBtns.margins(Rect(0, 0, 0, 8));
        auto openLogBtn = new Button(null, "Open log file"d);
        openLogBtn.click = delegate(Widget) { mgr.openLogFile(); return true; };
        auto openDirBtn = new Button(null, "Open logs folder"d);
        openDirBtn.click = delegate(Widget) { mgr.openLogsFolder(); return true; };
        logBtns.addChild(openLogBtn);
        logBtns.addChild(openDirBtn);
        col.addChild(logBtns);

        auto verbCb = new CheckBox(null, "Debug logging (verbose)"d);
        verbCb.checked = snap.verboseLogging;
        verbCb.click = delegate(Widget w) { mgr.setVerboseLogging((cast(CheckBox) w).checked); return true; };
        col.addChild(verbCb);

        scroll.contentWidget = col;
        dlg.addChild(scroll);
        dlg.addChild(dlg.createButtonsPanel([ACTION_CLOSE], 0, 0));
        dlg.show();
        return true;
    }
}
