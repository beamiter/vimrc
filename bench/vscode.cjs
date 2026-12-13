// VS Code loads this file as an extension test in a disposable profile.
const fs = require('node:fs');
const path = require('node:path');
const {performance} = require('node:perf_hooks');
const vscode = require('vscode');
const base = path.dirname(__dirname);
const log = record => fs.appendFileSync(path.join(base, 'code.jsonl'), JSON.stringify(record) + '\n');
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
const run = (...args) => vscode.commands.executeCommand(...args);

exports.activate = () => {};
exports.run = async function () {
  try {
    await delay(1000);
    for (const test of require('../cases.json')) {
      const file = path.join(base, 'files', test.name + '.txt');
      const original = fs.readFileSync(file, 'utf8');
      const replaced = original.replaceAll('targetId', 'newTarget');
      const doc = await vscode.workspace.openTextDocument(file);
      const editor = await vscode.window.showTextDocument(doc, {preview: false});
      await delay(350);
      for (let trial = -3; trial < test.runs; trial++) {
        editor.selection = new vscode.Selection(0, 0, 0, 0);
        await run('cursorTop');
        await delay(35);
        if (doc.getText() !== original || doc.isDirty ||
            editor.selections.length !== 1 || !editor.selection.isEmpty) {
          throw Error('unexpected initial state ' + test.name);
        }
        let start = performance.now();
        await run('editor.action.changeAll');
        const select = performance.now() - start;
        if (editor.selections.length !== test.count) throw Error('selection count ' + test.name);

        start = performance.now();
        await run('type', {text: 'newTarget'});
        const edit = performance.now() - start;
        if (doc.getText() !== replaced || !doc.isDirty) throw Error('incorrect edit ' + test.name);

        start = performance.now();
        await run('undo');
        const undo = performance.now() - start;
        if (doc.getText() !== original || doc.isDirty) throw Error('incorrect undo ' + test.name);
        if (trial >= 0) log({name: test.name, trial, select, edit, undo, total: select + edit + undo});
      }
      await run('workbench.action.closeActiveEditor');
    }
    log({done: true, version: vscode.version});
  } catch (error) {
    log({error: String(error), location: error.stack});
    throw error;
  }
};
