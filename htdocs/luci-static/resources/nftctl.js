'use strict';
'require baseclass';
'require dom';
'require fs';
'require ui';
'require poll';

// Shared "NFT Limiter Status" block: service state line + Enable / Disable /
// Restart controls. Rendered at the top of every subpage (Settings, Stats) so
// it is always visible, PBR-style. Self-loads and polls the nft chain.

// Stamped from the git tag at CI build time (see .github/workflows/build.yml).
var pkgVersion = '1.6.0';
var INIT = '/etc/init.d/nft-limiter';
var READ = '/usr/libexec/nft-limiter-read';

return baseclass.extend({
    pkgVersion: pkgVersion,

    // Resolve to the raw `nft -j list chain` output, or null if not loaded.
    // For a missing chain nft fails, but cgi-exec still answers 200 with an
    // empty body (it does not pass on the exit code), so check the content.
    probe: function() {
        return L.resolveDefault(fs.exec_direct(READ, ['chain']), null)
            .then(function(out) { return (out && /"chain":/.test(out)) ? out : null; });
    },

    // What the last rebuild refused or left out, or null when it took the
    // whole config: { refused: <why> } or { skipped: [ [rule number, value] ] }.
    problem: function() {
        return L.resolveDefault(fs.exec_direct(READ, ['state']), null).then(function(out) {
            var res = { refused: null, skipped: [] };
            String(out || '').split('\n').forEach(function(line) {
                var f = line.split('\t');
                if (f[0] === 'refused') res.refused = f[1] || '?';
                else if (f[0] === 'skipped' && f.length > 2) res.skipped.push([ f[1], f[2] ]);
            });
            return (res.refused || res.skipped.length) ? res : null;
        });
    },

    // Run an init verb (on/off/reapply) then refresh the block.
    runAction: function(box, cmd) {
        var self = this;
        return fs.exec(INIT, [cmd]).then(function(res) {
            if (res && res.code !== 0)
                ui.addNotification(null, E('p', {}, [
                    _('Service command failed (exit %d): %s').format(res.code, (res.stderr || res.stdout || '').trim())
                ]), 'danger');
            return self.refresh(box);
        }).catch(function(e) {
            ui.addNotification(null, E('p', {}, [ _('Service command failed: ') + e ]), 'danger');
        });
    },

    // Resolve to true if the service is enabled (boot symlink present), via the
    // init script's `enabled` verb. This is the master on/off that Enable/Disable
    // toggle — independent of whether the nft chain happens to be loaded — and it
    // doesn't disturb the shared UCI cache (the Settings form's unsaved changes).
    isEnabled: function() {
        return fs.exec(INIT, ['enabled'])
            .then(function(res) { return !!res && res.code === 0; })
            .catch(function() { return false; });
    },

    // Number of devices with rules in the loaded chain (dev_<n>_* comments).
    countDevices: function(out) {
        if (out == null) return 0;
        var seen = {}, m, re = /"comment":\s*"dev_(\d+)_/g;
        while ((m = re.exec(out)) !== null) seen[m[1]] = true;
        return Object.keys(seen).length;
    },

    refresh: function(box) {
        var self = this;
        return Promise.all([ this.isEnabled(), this.probe(), this.problem() ])
            .then(function(res) {
                self.fill(box, res[0], res[1], res[2]);
                if (typeof(self.onUpdate) == 'function')
                    self.onUpdate(res[0], res[1]);
            });
    },

    // (Re)render the inner content of the status box for one pass.
    //   enabled : master on/off -> Running/Stopped
    //   out     : raw nft chain output (null if not loaded) -> rule-count detail
    //   problem : problem() of the last rebuild -> a line for each thing the
    //             rules in force do not have, though the config does
    fill: function(box, enabled, out, problem) {
        var self = this;
        var stateTxt = enabled ? _('Running') : _('Stopped');
        var color    = enabled ? '#4CAF50' : '#f44336';

        // Problems only, shown when the service is enabled. The device count
        // is on the Rules heading; the page adds its own lines (self.extra,
        // e.g. the global limit indicator) under the state line.
        var detail = null;
        if (enabled && out === null)
            detail = _('no rules loaded');
        var alerts = [];
        if (enabled && problem) {
            if (problem.refused)
                alerts.push((out === null
                    ? _('The rules could not be loaded: %s')
                    : _('The last change was not applied and the rules from before it are still in force: %s')).format(problem.refused));
            problem.skipped.forEach(function(s) {
                alerts.push(_('Rule %s: "%s" is not an address and was left out').format(s[0], s[1]));
            });
        }

        // Grey out the button that would not change anything: Enable while
        // running, Disable and Restart while stopped.
        var btn = function(label, cls, cmd, disabled) {
            return E('button', {
                'class': 'cbi-button ' + cls,
                'disabled': disabled ? '' : null,
                'click': ui.createHandlerFn(self, 'runAction', box, cmd)
            }, label);
        };

        dom.content(box, [
            E('div', {}, [
                E('strong', {}, 'nft-limiter v' + pkgVersion + ' — '),
                E('span', { 'style': 'color:' + color + ';font-weight:bold' }, stateTxt),
                // The page supplies the download mode and an inline note
                // (the waste counter) for this line.
                (typeof self.modeLabel == 'function' && self.modeLabel()) ? ' (' + self.modeLabel() + ')' : '',
                self.inline || ''
            ]),
            detail ? E('div', { 'style': 'color:#666;margin-top:.2em' }, detail) : '',
            alerts.length ? E('div', { 'class': 'alert-message warning', 'style': 'margin:.4em 0' },
                alerts.map(function(a) { return E('div', {}, [ a ]); })) : '',
            self.extra || '',
            E('div', { 'style': 'margin-top:.6em' }, [
                btn(_('Enable'),  'cbi-button-apply',    'on',      enabled),  ' ',
                btn(_('Disable'), 'cbi-button-negative', 'off',     !enabled), ' ',
                btn(_('Restart'), 'cbi-button-action',   'reapply', !enabled)
            ])
        ]);
    },

    // Build the always-visible header: the page title and subtitle, the
    // service state and controls. Self-loads the real state and polls every
    // 5s. onUpdate(enabled, out), if given, runs after each poll; extra, if
    // given, is a node shown under the state line; opts.modeLabel() names
    // the mode shown in brackets, opts.inline is a node appended to the line.
    render: function(onUpdate, extra, opts) {
        var self = this;
        self.onUpdate = onUpdate;
        self.extra = extra;
        self.modeLabel = opts && opts.modeLabel;
        self.inline = opts && opts.inline;
        var box = E('div', { 'style': 'margin:.25em 0 1em' });
        self.fill(box, false, null);
        self.refresh(box);
        poll.add(function() { return self.refresh(box); }, 5);
        return E('div', { 'class': 'cbi-section' }, [
            E('h2', {}, [
                _('NFT Limiter'),
                E('span', { 'style': 'font-size:13px;font-weight:normal;color:#888;margin-left:.6em;vertical-align:middle' },
                    _('Per-device bandwidth control via nftables rate limiting. Requires OpenWrt 25.12+ with firewall4 / nftables.'))
            ]),
            box
        ]);
    }
});
