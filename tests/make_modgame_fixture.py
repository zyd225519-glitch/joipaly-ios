#!/usr/bin/env python3
"""Generate a tiny RPG Maker-style mod fixture for GameBox CI.

It exercises the browser ModManager bridge end-to-end:
  * ModManager script interception and #MODS TXT LINES metadata parsing
  * dependency ordering (ModsSettings -> Alpha -> Beta -> sub/Gamma)
  * nested mod script paths
  * Node fs/path/process shims (existsSync, readFileSync)
  * Utils.isNwjs() being forced false
"""
import json
import os
import sys
import zipfile


def meta_line(obj):
    return "// " + json.dumps(obj, ensure_ascii=False)


def metadata(decls):
    return "\n".join(
        ["// #MODS TXT LINES:"]
        + [meta_line(d) for d in decls]
        + ["// #MODS TXT LINES END"]
    ) + "\n"


def mod_script(decls, body):
    return metadata(decls) + "(function(){\n" + body + "\n})();\n"


INDEX = """<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>ModCompat fixture</title></head>
<body style="background:#111;color:#eee;font-family:monospace">
<script>window.Utils = { isNwjs: function(){ return true; } };</script>
<script src="js/rpg_core.js"></script>
<script src="js/modManager.js"></script>
<script src="js/main.js"></script>
</body></html>
"""

MAIN = """window.__GB_TEST_MODS__ = [];
(function(){
  function ready(){
    var data = {
      mods: window.__GB_TEST_MODS__,
      declared: window.__GB_TEST_MOD_NAMES__,
      fs: window.__GB_TEST_FS__,
      isNwjs: (window.Utils && Utils.isNwjs ? Utils.isNwjs() : null)
    };
    var pre = document.createElement('pre');
    pre.id = 'gbmodresult';
    pre.textContent = JSON.stringify(data, null, 2);
    document.body.appendChild(pre);
    document.title = 'GBMOD ' + window.__GB_TEST_MODS__.join(',');
  }
  window.onload = function(){
    ModManager.getModsList().then(function(mods){
      window.__GB_TEST_MOD_NAMES__ = mods.map(function(m){ return m.name; });
      return ModManager.loadMods(mods);
    }).then(ready).catch(function(e){
      document.title = 'GBMODERROR ' + e;
      var pre = document.createElement('pre');
      pre.id = 'gbmodresult';
      pre.textContent = String(e && e.stack || e);
      document.body.appendChild(pre);
    });
  };
})();
"""

MODMANAGER_ORIGINAL = """// This file is replaced by the GameBox ModManager bridge in Mod mode.
window.__ORIGINAL_MODMANAGER__ = true;
require('fs');
"""


def build(out_path):
    files = {}
    files["www/index.html"] = INDEX
    files["www/js/rpg_core.js"] = "window.__GB_FIXTURE_RPG_CORE__ = true;\n"
    files["www/js/modManager.js"] = MODMANAGER_ORIGINAL
    files["www/js/main.js"] = MAIN

    files["www/mods/ModsSettings.js"] = mod_script(
        [{"name": "ModsSettings", "status": True, "parameters": {"version": "1.0"}}],
        "window.__GB_TEST_MODS__.push('ModsSettings');",
    )
    files["www/mods/Alpha.js"] = mod_script(
        [
            {"name": "ModsSettings", "status": True, "parameters": {"optional": True}},
            {"name": "Alpha", "status": True, "parameters": {"version": "1.0", "displayedName": "Alpha"}},
        ],
        """
var fs = require('fs');
window.__GB_TEST_FS__ = window.__GB_TEST_FS__ || {};
window.__GB_TEST_FS__.existsAlpha = fs.existsSync('/GameBox/www/mods/Alpha.js');
window.__GB_TEST_FS__.existsMissing = fs.existsSync('/GameBox/www/mods/NoSuchFile.js');
try {
  window.__GB_TEST_FS__.readMainLength = fs.readFileSync('/GameBox/www/js/main.js', 'utf8').length;
} catch (e) {
  window.__GB_TEST_FS__.readError = String(e);
}
window.__GB_TEST_MODS__.push('Alpha');
""",
    )
    files["www/mods/Beta.js"] = mod_script(
        [
            {"name": "Alpha", "status": True, "parameters": {"optional": True}},
            {"name": "Beta", "status": True, "parameters": {"version": "1.0"}},
        ],
        "window.__GB_TEST_MODS__.push('Beta');",
    )
    # This top-level declaration points at a nested mod: mods/sub/Gamma.js.
    files["www/mods/Bundle.js"] = mod_script(
        [
            {"name": "Beta", "status": True, "parameters": {"optional": True}},
            {"name": "sub/Gamma", "status": True, "parameters": {"version": "1.0"}},
        ],
        "window.__GB_TEST_BUNDLE_LOADED__ = true;",
    )
    files["www/mods/sub/Gamma.js"] = """
(function(){
  window.__GB_TEST_MODS__.push('sub/Gamma');
  window.__GB_TEST_FS__ = window.__GB_TEST_FS__ || {};
  window.__GB_TEST_FS__.gammaIsNwjs = (window.Utils && Utils.isNwjs ? Utils.isNwjs() : null);
})();
"""
    files["www/js/loaders/localModsLoader.js"] = "// placeholder: not needed in browser mode\n"

    with zipfile.ZipFile(out_path, "w", zipfile.ZIP_DEFLATED) as z:
        for name, content in sorted(files.items()):
            z.writestr(name, content)
    print("wrote", out_path, len(files), "files")


if __name__ == "__main__":
    build(sys.argv[1])
