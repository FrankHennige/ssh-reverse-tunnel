// semantic-release-Plugin (aus Hennige-IT/Shop bzw. Stacks/Clusters): schreibt die nächste
// Version und die generierten Release-Notes nach <dir>/ (Default release-next/),
// damit der CI-Job `version` (ci.yml) beides als Job-Output/Artifact an den
// publish-Job (v*-Tag + Gitea-Release) weiterreichen kann. Schreibt bewusst
// NICHT nach Git — der dry-run der .releaserc.yml bleibt rein lesend;
// veröffentlicht wird erst auf dem main-Push nach dem (PR-)Gate.
//
// Reihenfolge in semantic-release: analyzeCommits -> verifyRelease ->
// generateNotes. Die Version steht ab verifyRelease fest, die Notes erst nach
// @semantic-release/release-notes-generator — deshalb zwei Hooks:
//   verifyRelease: Version (und Notes, falls schon vorhanden)
//   generateNotes: Notes — NACH dem Generator positioniert, gibt sie unverändert
//                  zurück, damit semantic-release sie weiterverwenden kann
const fs = require("node:fs/promises");
const path = require("node:path");

async function write(dir, { version, notes }) {
  await fs.mkdir(dir, { recursive: true });
  await fs.writeFile(path.join(dir, "version"), String(version));
  if (notes !== undefined && notes !== null) {
    await fs.writeFile(path.join(dir, "notes.md"), notes);
  }
}

module.exports = {
  async verifyRelease(pluginConfig, { nextRelease, logger }) {
    const dir = pluginConfig.dir || "release-next";
    await write(dir, nextRelease);
    logger.log(`capture-next-release: Version ${nextRelease.version} nach ${dir}/ geschrieben.`);
  },
  async generateNotes(pluginConfig, { nextRelease, logger }) {
    const dir = pluginConfig.dir || "release-next";
    await write(dir, nextRelease);
    logger.log(`capture-next-release: Release-Notes für ${nextRelease.version} nach ${dir}/ geschrieben (${(nextRelease.notes || "").length} Zeichen).`);
    return nextRelease.notes;
  },
};
