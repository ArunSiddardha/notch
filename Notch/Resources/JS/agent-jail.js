// Notch agent jail: blocks file writes outside the agent's own folder (runs before Write/Edit/MultiEdit/NotebookEdit).
ObjC.import('Foundation'); ObjC.import('stdlib');
function readStdin() { const d = $.NSFileHandle.fileHandleWithStandardInput.readDataToEndOfFile; return $.NSString.alloc.initWithDataEncoding(d, $.NSUTF8StringEncoding).js; }
function err(s) { $.NSFileHandle.fileHandleWithStandardError.writeData($.NSString.alloc.initWithString(s).dataUsingEncoding($.NSUTF8StringEncoding)); }
function real(p) { return $(p).stringByStandardizingPath.stringByResolvingSymlinksInPath.js; }
let ev = {}; try { ev = JSON.parse(readStdin()); } catch (e) { err('Notch: could not read the tool request'); $.exit(2); }
const ti = ev.tool_input || {}, target = ti.file_path || ti.notebook_path || ti.path || '';
const root = real(ev.cwd || '');
if (!target) $.exit(0);
let abs = target.startsWith('/') ? target : (root + '/' + target);
// resolve the deepest existing parent so new files are checked against their real folder
let probe = abs; while (probe !== '/' && !$.NSFileManager.defaultManager.fileExistsAtPath(probe)) probe = $(probe).stringByDeletingLastPathComponent.js;
const resolved = real(probe) + abs.slice(probe.length);
if (root && (resolved === root || resolved.startsWith(root + '/')) && !resolved.includes('/../')) $.exit(0);
err('Notch keeps agents inside their own folder (' + root + '). Write the file there instead.'); $.exit(2);
