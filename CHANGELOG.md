# Changelog

## [0.3.0](https://github.com/misospace/windowstead/compare/0.2.0...0.3.0) (2027-01-02)


### Features

* **deps:** update dependency aqua:casey/just (1.59.0 → 1.60.0) ([#598](https://github.com/misospace/windowstead/issues/598)) ([5a8a57e](https://github.com/misospace/windowstead/commit/5a8a57e24dd62b6776df16953ef61419e367d6d7))


### Bug Fixes

* **ci:** isolate release publish concurrency group ([#549](https://github.com/misospace/windowstead/issues/549)) ([26811b4](https://github.com/misospace/windowstead/commit/26811b48b08869cfb316ba51423e301a85529459))
* **ci:** keep published release assets when a publish rerun fails ([#597](https://github.com/misospace/windowstead/issues/597)) ([3d1a1e6](https://github.com/misospace/windowstead/commit/3d1a1e6ceb90c3e75151993fb9e6caa3fef4a78c))
* **ci:** re-upload a detached asset on the release keep path ([#600](https://github.com/misospace/windowstead/issues/600)) ([9f5b53a](https://github.com/misospace/windowstead/commit/9f5b53a38cd37b0a51dbf423cf73e7dff9219522))
* **ci:** verify release assets by content digest, not name alone ([#603](https://github.com/misospace/windowstead/issues/603)) ([#605](https://github.com/misospace/windowstead/issues/605)) ([156587f](https://github.com/misospace/windowstead/commit/156587ff6bd94c6e7e23206bb5f5c78ce5f23ee1))
* **save:** add cross-process save lock (issue [#608](https://github.com/misospace/windowstead/issues/608)) ([#618](https://github.com/misospace/windowstead/issues/618)) ([2becb57](https://github.com/misospace/windowstead/commit/2becb57c2647bacc884dd2c512dd9b7bb388f633))
* **save:** block startup resets when the existing save cannot be backed up ([#599](https://github.com/misospace/windowstead/issues/599)) ([a66aa7e](https://github.com/misospace/windowstead/commit/a66aa7efe2bbe82f46b1cd98c1c47fd9cb358fd8))
* **save:** guard remaining _local_storage_reader call sites against non-Dictionary hook values ([#572](https://github.com/misospace/windowstead/issues/572)) ([82e8ae8](https://github.com/misospace/windowstead/commit/82e8ae855f23f8506f90e13b9786bb7e99952568))
* **save:** heal per-build delivered/progress, reject unknown build kinds ([#552](https://github.com/misospace/windowstead/issues/552)) ([1b8931e](https://github.com/misospace/windowstead/commit/1b8931e319cca215fec898de2c5e43c9ffca7ee6))
* **save:** keep the previous undo snapshot when a backup restore fails ([#595](https://github.com/misospace/windowstead/issues/595)) ([#602](https://github.com/misospace/windowstead/issues/602)) ([654aafb](https://github.com/misospace/windowstead/commit/654aafbc89b8837b2d15c9a74709ae942db1d407))
* **save:** reject malformed save_version before conversion ([#567](https://github.com/misospace/windowstead/issues/567)) ([#575](https://github.com/misospace/windowstead/issues/575)) ([a5de59f](https://github.com/misospace/windowstead/commit/a5de59f3c9c16f289967ad735e381103bc78544f))
* **save:** reject negative per-build delivered quantities at the schema gate ([#576](https://github.com/misospace/windowstead/issues/576)) ([27f76c2](https://github.com/misospace/windowstead/commit/27f76c264ad2529a068a77204b0d46c5beddc4b9))
* **save:** route load_settings() web branch through the _local_storage_reader hook ([#554](https://github.com/misospace/windowstead/issues/554)) ([72e375b](https://github.com/misospace/windowstead/commit/72e375b37e835b7bf74ab013ddc95b17eab0d11b))
* **save:** surface cold-start restore rejections through the startup notice path ([#560](https://github.com/misospace/windowstead/issues/560)) ([e7cbfeb](https://github.com/misospace/windowstead/commit/e7cbfebdbba7754cd97866aa02d51002f04ee5da)), refs [#540](https://github.com/misospace/windowstead/issues/540)
* **save:** surface stranded restore metadata when the preserving write also fails ([#621](https://github.com/misospace/windowstead/issues/621)) ([#624](https://github.com/misospace/windowstead/issues/624)) ([4c1a9f2](https://github.com/misospace/windowstead/commit/4c1a9f2f020e363a393679fff6c01414103b183a))
* **save:** validate per-build reserved maps at the schema gate ([#568](https://github.com/misospace/windowstead/issues/568)) ([ea67e44](https://github.com/misospace/windowstead/commit/ea67e44a6268a1144a64f1283858db7895f58141))
* **settings:** coalesce zoom/focus settings writes with a debounced save ([#555](https://github.com/misospace/windowstead/issues/555)) ([064fd80](https://github.com/misospace/windowstead/commit/064fd8011fcc9af016c02d8c767c34082cace30d))
* **settings:** latch save notices on delivery and flush settings before persist on quit ([#559](https://github.com/misospace/windowstead/issues/559)) ([db92deb](https://github.com/misospace/windowstead/commit/db92debb06dc577420e397e8a406de590981590a))
* **settings:** route tick-speed slider writes through request_settings_save() ([#556](https://github.com/misospace/windowstead/issues/556)) ([#573](https://github.com/misospace/windowstead/issues/573)) ([084e0ea](https://github.com/misospace/windowstead/commit/084e0ea1fdc1ea5620a273dfbc987555a9b42495))
* **tests:** leave no undo-slot residue after the backup UI suite ([#609](https://github.com/misospace/windowstead/issues/609)) ([#614](https://github.com/misospace/windowstead/issues/614)) ([0d20991](https://github.com/misospace/windowstead/commit/0d209912ec9205e63fac34c23367f8609fb03016))
* **tests:** stash developer backups instead of deleting them in the dock-side suite ([#606](https://github.com/misospace/windowstead/issues/606)) ([#607](https://github.com/misospace/windowstead/issues/607)) ([3b9627e](https://github.com/misospace/windowstead/commit/3b9627e411c67bd826406f252a77695210018195))
* use null as bootstrap_state's omitted-identity marker ([#623](https://github.com/misospace/windowstead/issues/623)) ([#625](https://github.com/misospace/windowstead/issues/625)) ([ef3264d](https://github.com/misospace/windowstead/commit/ef3264dd39924ab7a61dcae4603178a785bc5628))
* **workflows:** gate /ai-review comments on write or triage access ([#548](https://github.com/misospace/windowstead/issues/548)) ([#564](https://github.com/misospace/windowstead/issues/564)) ([ef8f037](https://github.com/misospace/windowstead/commit/ef8f037f52b38fcd313e5e31ca141a79c6cefe2a))


### Chores

* **ci:** migrate Kanmon to v4 ([#593](https://github.com/misospace/windowstead/issues/593)) ([8384ad5](https://github.com/misospace/windowstead/commit/8384ad54d4e0ca8d3526d35124ff222bcb055af1))
* commit missing .gd.uid files for GDScript sources ([#615](https://github.com/misospace/windowstead/issues/615)) ([#620](https://github.com/misospace/windowstead/issues/620)) ([31c21c1](https://github.com/misospace/windowstead/commit/31c21c1ebcca07db47124bcf06718f576ed018ed))
* remove U+FFFD-named junk file from repository root ([#622](https://github.com/misospace/windowstead/issues/622)) ([#626](https://github.com/misospace/windowstead/issues/626)) ([46d104c](https://github.com/misospace/windowstead/commit/46d104c7c336604f0babba9f37083bad10ec0f37))
* **toolchain:** bump Godot pin to 4.8 past affected versions ([#581](https://github.com/misospace/windowstead/issues/581)) ([b9d9748](https://github.com/misospace/windowstead/commit/b9d97487666553f94369d0f47c20e78431a615f8))


### Documentation

* add SECURITY.md ([#577](https://github.com/misospace/windowstead/issues/577)) ([f180d81](https://github.com/misospace/windowstead/commit/f180d814e033e0ca45214ca8d2d45f139e8ff41d))
* refresh contributor and design docs for modular scripts layout and Web export (issue [#586](https://github.com/misospace/windowstead/issues/586)) ([#588](https://github.com/misospace/windowstead/issues/588)) ([39152bc](https://github.com/misospace/windowstead/commit/39152bc7af5c5c27cf7e7a87dc9f5c7b7a834d5a))

## [0.2.0](https://github.com/misospace/windowstead/compare/0.1.0...0.2.0) (2026-11-26)


### Features

* give players a visible Restore Backup action with confirmation (issue [#521](https://github.com/misospace/windowstead/issues/521)) ([#527](https://github.com/misospace/windowstead/issues/527)) ([a3e13df](https://github.com/misospace/windowstead/commit/a3e13df18141e5d396df008e4278ead2163baa8c))
* **save:** snapshot the live save before restoring so undo exists (issue [#525](https://github.com/misospace/windowstead/issues/525)) ([#530](https://github.com/misospace/windowstead/issues/530)) ([2df9cd6](https://github.com/misospace/windowstead/commit/2df9cd60544f4247a1ddf0cc5e7a55ec5c84b108))


### Bug Fixes

* back up the save before the startup dock-orientation bootstrap (issue [#515](https://github.com/misospace/windowstead/issues/515)) ([#518](https://github.com/misospace/windowstead/issues/518)) ([2183f31](https://github.com/misospace/windowstead/commit/2183f31aecd5d691d5105a9e807d5badc3e1fd09))
* **goals:** count only completed builds in any_build goal progress (issue [#478](https://github.com/misospace/windowstead/issues/478)) ([#481](https://github.com/misospace/windowstead/issues/481)) ([d47adc5](https://github.com/misospace/windowstead/commit/d47adc591971f7690c4c1fab0c3cec3928b2f367))
* **release:** accept one leading v in the shared release tag validator (issue [#491](https://github.com/misospace/windowstead/issues/491)) ([#493](https://github.com/misospace/windowstead/issues/493)) ([9838c63](https://github.com/misospace/windowstead/commit/9838c63fcf33065bfe84038cb8a251e4b0d0f822))
* **release:** harden macOS version injection against tag and preset drift (issue [#452](https://github.com/misospace/windowstead/issues/452)) ([#457](https://github.com/misospace/windowstead/issues/457)) ([276732f](https://github.com/misospace/windowstead/commit/276732fdd9ba899ac6cfda5148928a0815a76ba4))
* **release:** package all generated Web export assets and verify HTML references ([#458](https://github.com/misospace/windowstead/issues/458)) ([5923a2e](https://github.com/misospace/windowstead/commit/5923a2ebd9d33a0db7c30d0a6a80435eeb026592)), closes [#449](https://github.com/misospace/windowstead/issues/449)
* **release:** roll back partial asset uploads on publish failure ([#454](https://github.com/misospace/windowstead/issues/454)) ([5df24e0](https://github.com/misospace/windowstead/commit/5df24e0c322e4f36201a415ffd03ff4049ef9c24))
* **save:** back-fill missing workers, builds, and next_build_id (issue [#483](https://github.com/misospace/windowstead/issues/483)) ([#488](https://github.com/misospace/windowstead/issues/488)) ([c12c208](https://github.com/misospace/windowstead/commit/c12c20829eefba0adf836f1719ac8828d931cb86))
* **save:** copy via verified temp file + rename so a failed copy can't truncate the destination ([#531](https://github.com/misospace/windowstead/issues/531)) ([83a5582](https://github.com/misospace/windowstead/commit/83a558261467d1433109c9bd164ac99f45e4f4ba))
* **save:** gate save loads before the dock anchor is applied (issue [#466](https://github.com/misospace/windowstead/issues/466)) ([#470](https://github.com/misospace/windowstead/issues/470)) ([730f756](https://github.com/misospace/windowstead/commit/730f7561263adafeb8c52070adedcc42a3d40a74))
* **save:** never persist an unstarted colony so startup exits keep the save (issue [#513](https://github.com/misospace/windowstead/issues/513)) ([#516](https://github.com/misospace/windowstead/issues/516)) ([c3d8664](https://github.com/misospace/windowstead/commit/c3d8664adcdf0b6f8bb8e9ab90efdab8715e68c6))
* **save:** reject out-of-bounds worker task targets and guard task tile access (issue [#477](https://github.com/misospace/windowstead/issues/477)) ([#480](https://github.com/misospace/windowstead/issues/480)) ([7137bd6](https://github.com/misospace/windowstead/commit/7137bd67347f6be681e242ae301ad8c4d57bc167))
* **save:** stage the destination around Windows replace so previous bytes survive (issue [#534](https://github.com/misospace/windowstead/issues/534)) ([#537](https://github.com/misospace/windowstead/issues/537)) ([50fc1f6](https://github.com/misospace/windowstead/commit/50fc1f6027d4f73d497ad0c660436b6eea60ab7b))
* **settings:** validate and heal persisted settings on load (issue [#490](https://github.com/misospace/windowstead/issues/490)) ([#496](https://github.com/misospace/windowstead/issues/496)) ([553f359](https://github.com/misospace/windowstead/commit/553f3591c96de011b049180ac202baccdc1c5ad0))
* **sim:** spread ambient supply drops across open ground (issue [#492](https://github.com/misospace/windowstead/issues/492)) ([#494](https://github.com/misospace/windowstead/issues/494)) ([655778b](https://github.com/misospace/windowstead/commit/655778b44097df1b44ff662dcbdd4a2197585f53))
* **sim:** stop terminal milestone re-firing every tick (issue [#476](https://github.com/misospace/windowstead/issues/476)) ([#479](https://github.com/misospace/windowstead/issues/479)) ([170d158](https://github.com/misospace/windowstead/commit/170d158afdbfbd6e3f0f0d44b98f3e701069192f))
* **startup:** gate cold chrome on has_persistable_colony() (issue [#529](https://github.com/misospace/windowstead/issues/529)) ([#536](https://github.com/misospace/windowstead/issues/536)) ([52193e6](https://github.com/misospace/windowstead/commit/52193e63226752cd44d9574994f0fb122f90109d))
* **startup:** make popup and chrome render paths safe before a colony exists (issue [#519](https://github.com/misospace/windowstead/issues/519)) ([#528](https://github.com/misospace/windowstead/issues/528)) ([9dbc253](https://github.com/misospace/windowstead/commit/9dbc25368a2c022571c23fcdfa639a05e1ea283b))
* **startup:** surface load-failure notices at the cold menu (issue [#520](https://github.com/misospace/windowstead/issues/520)) ([#541](https://github.com/misospace/windowstead/issues/541)) ([289de75](https://github.com/misospace/windowstead/commit/289de7501764cd6f54646576b874c66ee4338463))
* **tooling:** resolve Godot binary from godot-toolchain.json in .justfile ([#469](https://github.com/misospace/windowstead/issues/469)) ([18a7d27](https://github.com/misospace/windowstead/commit/18a7d27665788d6175083ec7d07bb9fcd6bd964c))


### Chores

* add LiteLLM review session affinity ([#532](https://github.com/misospace/windowstead/issues/532)) ([54268ea](https://github.com/misospace/windowstead/commit/54268ea1f361e8f408b6748cdda84a78ef8f55a5))


### Documentation

* keep Godot binary example commands version-independent ([#473](https://github.com/misospace/windowstead/issues/473)) ([1bb386b](https://github.com/misospace/windowstead/commit/1bb386b7c4bf7ceb36334968e9635c7a6fe9ac3e))
* **release:** document release-notes omission root cause (issue [#497](https://github.com/misospace/windowstead/issues/497)) ([#500](https://github.com/misospace/windowstead/issues/500)) ([b844831](https://github.com/misospace/windowstead/commit/b8448311589b11cab3f256d6a7f5db8d760fee44))
* require concise source comments ([#547](https://github.com/misospace/windowstead/issues/547)) ([dccb926](https://github.com/misospace/windowstead/commit/dccb92650ee19900af122671e51b6c470f71413d))
* **toolchain:** build checksum-example URLs from the godot-toolchain.json pin ([#474](https://github.com/misospace/windowstead/issues/474)) ([80e1613](https://github.com/misospace/windowstead/commit/80e16134ea7bb1fe33d25dc0727bc10d68cac47f))


### Refactors

* **startup:** share the seed-push-redraw notice helper (issue [#520](https://github.com/misospace/windowstead/issues/520) review) ([#542](https://github.com/misospace/windowstead/issues/542)) ([0e48f87](https://github.com/misospace/windowstead/commit/0e48f875a01eaa8c05ca57ee239d744e1dd7805c))

## [0.1.0](https://github.com/misospace/windowstead/compare/0.0.22...0.1.0) (2026-10-27)


### Features

* **deps:** update dependency aqua:casey/just (1.58.0 → 1.59.0) ([#430](https://github.com/misospace/windowstead/issues/430)) ([2fe62da](https://github.com/misospace/windowstead/commit/2fe62dab6b910deeaaace014fe6e8ac62c021f45))
* **review:** adopt repository skills and v3.6.0 ([#434](https://github.com/misospace/windowstead/issues/434)) ([e82afff](https://github.com/misospace/windowstead/commit/e82afff20ce521771ffbaef58319798726f4e6a5))


### Bug Fixes

* **backup:** retain newest same-second snapshots (issue [#411](https://github.com/misospace/windowstead/issues/411)) ([#420](https://github.com/misospace/windowstead/issues/420)) ([ba165d2](https://github.com/misospace/windowstead/commit/ba165d2a33a78dde18e997007d294937e6729889))
* **colony-sim:** make haul-speed reward actually move workers faster (issue [#414](https://github.com/misospace/windowstead/issues/414)) ([#427](https://github.com/misospace/windowstead/issues/427)) ([6ea43c5](https://github.com/misospace/windowstead/commit/6ea43c587960f92990ce1c7a9c9282ad8c1fc620))
* **persistence:** surface save_settings write result (issue [#409](https://github.com/misospace/windowstead/issues/409)) ([#425](https://github.com/misospace/windowstead/issues/425)) ([4042350](https://github.com/misospace/windowstead/commit/4042350d4cd57237ebca8bde910b36cee3dc1fcb))
* **release:** derive Apple-conforming CFBundleVersion from the release tag ([#451](https://github.com/misospace/windowstead/issues/451)) ([2014d9e](https://github.com/misospace/windowstead/commit/2014d9e0f9bfccd1c005407e76d9b8079e0cb682))
* **release:** gate all asset uploads behind a publish job ([#443](https://github.com/misospace/windowstead/issues/443)) ([#445](https://github.com/misospace/windowstead/issues/445)) ([842168e](https://github.com/misospace/windowstead/commit/842168e38ff304c9e32e065e85fafa6fd468ae42))
* **release:** load tag validator from main ([1afd5a9](https://github.com/misospace/windowstead/commit/1afd5a93e85cdfe11c182e3a1c670e1ca63bbc6d))
* **release:** scope contents write to the publish job ([#446](https://github.com/misospace/windowstead/issues/446)) ([#450](https://github.com/misospace/windowstead/issues/450)) ([a3c698f](https://github.com/misospace/windowstead/commit/a3c698fe208b3bfa12f49506a278fb0303aed36c))
* **release:** upload assets with bot token ([31e46b0](https://github.com/misospace/windowstead/commit/31e46b079949bdbbd1ac7b1bcc6279f72b0e58c9))
* **release:** upload assets without patching release ([09d716e](https://github.com/misospace/windowstead/commit/09d716e627ddc84c42a9dd9937880586e61d8cbb))
* **review:** enable specialist Anthropic effort support ([#442](https://github.com/misospace/windowstead/issues/442)) ([9d74190](https://github.com/misospace/windowstead/commit/9d74190ba972c09c37fca0d2aaa55011a5949501))
* **save:** stop migrate_save from writing to disk during load ([#401](https://github.com/misospace/windowstead/issues/401)) ([a92f45b](https://github.com/misospace/windowstead/commit/a92f45b8e12e63c77a8869d466c90a0e51fd8d72)), closes [#397](https://github.com/misospace/windowstead/issues/397)
* **sim:** heal malformed legacy recruits into the post-[#436](https://github.com/misospace/windowstead/issues/436) shape on load ([#439](https://github.com/misospace/windowstead/issues/439)) ([4c8c8c1](https://github.com/misospace/windowstead/commit/4c8c8c1f6ca3766981a11fb9500f0e7139e167d4))
* **sim:** initialize recruited workers with valid positions and idle tasks ([#438](https://github.com/misospace/windowstead/issues/438)) ([463a006](https://github.com/misospace/windowstead/commit/463a006dde6e08c6b2f37059e2eb7f9be3fe69c6)), closes [#436](https://github.com/misospace/windowstead/issues/436)
* **web-backup:** prune candidate dictionary before writing BACKUP_STORAGE_KEY (issue [#421](https://github.com/misospace/windowstead/issues/421)) ([#429](https://github.com/misospace/windowstead/issues/429)) ([9ee1666](https://github.com/misospace/windowstead/commit/9ee1666ac2cbf34e25c73f687a95b42cbe5f69d4))
* **web:** back up and restore the localStorage save across a reset ([#404](https://github.com/misospace/windowstead/issues/404)) ([#419](https://github.com/misospace/windowstead/issues/419)) ([5029948](https://github.com/misospace/windowstead/commit/5029948f0bd551dacbf0eed804590d277c5b82f9))
* **web:** flush debounced save on tab close via window.onbeforeunload (issue [#403](https://github.com/misospace/windowstead/issues/403)) ([#424](https://github.com/misospace/windowstead/issues/424)) ([81cd83f](https://github.com/misospace/windowstead/commit/81cd83f13f29f6e959e32da0b9f332077a9447ca))
* **web:** report localStorage save success via sentinel completion value ([#410](https://github.com/misospace/windowstead/issues/410)) ([fc6f9ab](https://github.com/misospace/windowstead/commit/fc6f9ab12f453c161fa00de59a8c8ae64c178b79))
* **web:** route save_game/load_game path to per-key localStorage slot (issue [#398](https://github.com/misospace/windowstead/issues/398)) ([#423](https://github.com/misospace/windowstead/issues/423)) ([fcf0d73](https://github.com/misospace/windowstead/commit/fcf0d73527af94511a58f833cd971dacecbaf175))


### Chores

* **ai-review:** upgrade reviewer to v3.2.0 ([#412](https://github.com/misospace/windowstead/issues/412)) ([f695006](https://github.com/misospace/windowstead/commit/f6950060c0148dd327fc7105abe978fda31a9204))
* **ci:** disable experimental requirement tracing ([#433](https://github.com/misospace/windowstead/issues/433)) ([f5a792f](https://github.com/misospace/windowstead/commit/f5a792f7313edf88347d017854dc4cf5caafd33d))
* **game-state:** remove dead save_supported flag (issue [#415](https://github.com/misospace/windowstead/issues/415)) ([#428](https://github.com/misospace/windowstead/issues/428)) ([7cb0072](https://github.com/misospace/windowstead/commit/7cb00722c21bfa598dee4b2516b99b6f7f1b5985))


### Documentation

* refresh save-format section against current validation/migration behavior (issue [#416](https://github.com/misospace/windowstead/issues/416)) ([#426](https://github.com/misospace/windowstead/issues/426)) ([9ee2598](https://github.com/misospace/windowstead/commit/9ee2598b41e46b1efd672b379ccdc2402e6752f9))

## [0.0.22](https://github.com/misospace/windowstead/compare/0.0.21...0.0.22) (2026-09-20)


### Bug Fixes

* 329: Validate reserved_resources, milestone, and build-id fields in save schema ([#336](https://github.com/misospace/windowstead/issues/336)) ([8035fe6](https://github.com/misospace/windowstead/commit/8035fe6e7287fe0a446379815837a9cc404d65ea)), closes [#329](https://github.com/misospace/windowstead/issues/329)
* 330: ambient break event leaked gather reservations ([#337](https://github.com/misospace/windowstead/issues/337)) ([109d2fd](https://github.com/misospace/windowstead/commit/109d2fd30e6eeb5567dfaef772098cdb7a8a54e3)), closes [#330](https://github.com/misospace/windowstead/issues/330)
* 349 ([#354](https://github.com/misospace/windowstead/issues/354)) ([4183164](https://github.com/misospace/windowstead/commit/418316494cc2afe3de33c543bd75357a8dc90f1c)), closes [#349](https://github.com/misospace/windowstead/issues/349)
* **colony-sim:** apply food slowdown to post-reward build speed ([#393](https://github.com/misospace/windowstead/issues/393)) ([d4e7e60](https://github.com/misospace/windowstead/commit/d4e7e60099b1a03716e0da8a7f68ab05dc45799e)), closes [#390](https://github.com/misospace/windowstead/issues/390)
* **colony:** refund carried resources and release build reservation on ambient break ([#367](https://github.com/misospace/windowstead/issues/367)) ([81babb2](https://github.com/misospace/windowstead/commit/81babb2416ecc6d19380d958efa0abfb4d5add0f)), closes [#363](https://github.com/misospace/windowstead/issues/363)
* **event-log:** preserve RichTextLabel scroll across event_rev bumps ([#382](https://github.com/misospace/windowstead/issues/382)) ([b497842](https://github.com/misospace/windowstead/commit/b4978428be10303cf874d52ec04fa2314010590f)), closes [#380](https://github.com/misospace/windowstead/issues/380)
* **overlay:** key worker sprites by stable identity, not array index ([#372](https://github.com/misospace/windowstead/issues/372)) ([0297b3b](https://github.com/misospace/windowstead/commit/0297b3b4922a0f48b0715f7ca1cb5b7b6a229f1e)), closes [#364](https://github.com/misospace/windowstead/issues/364)
* **persist:** only clear dirty after a successful save so a forced Save retries ([#383](https://github.com/misospace/windowstead/issues/383)) ([989b9d8](https://github.com/misospace/windowstead/commit/989b9d8d8e8af94656f066c9b4b81d05ddf67b66)), closes [#379](https://github.com/misospace/windowstead/issues/379)
* **persist:** stamp save_version before saving and remove dead code ([#352](https://github.com/misospace/windowstead/issues/352)) ([4be3647](https://github.com/misospace/windowstead/commit/4be3647bdbebe8fd44a23493b795867504feebb2)), closes [#345](https://github.com/misospace/windowstead/issues/345)
* **release-ci:** source macOS bundle version from env.RELEASE_TAG not github.ref_name ([#387](https://github.com/misospace/windowstead/issues/387)) ([44368e7](https://github.com/misospace/windowstead/commit/44368e7737c5d45ddad49078305bae4aef765a51)), closes [#385](https://github.com/misospace/windowstead/issues/385)
* **release:** validate release_tag with shared regex before sed interpolation ([#395](https://github.com/misospace/windowstead/issues/395)) ([0e4c0c9](https://github.com/misospace/windowstead/commit/0e4c0c9ec888b25408bd75a1ca6344f34a0ac755)), closes [#391](https://github.com/misospace/windowstead/issues/391)
* **save-schema:** validate each events[] entry's shape at load time ([#394](https://github.com/misospace/windowstead/issues/394)) ([6dfd98e](https://github.com/misospace/windowstead/commit/6dfd98e6af6aaa47b037f44638f605064984a585)), closes [#392](https://github.com/misospace/windowstead/issues/392)
* **save:** back-fill state.resources and state.harvested on load ([#381](https://github.com/misospace/windowstead/issues/381)) ([61e05db](https://github.com/misospace/windowstead/commit/61e05dba1a7521e19af9c7b1687b7a2f3d0d5f08)), closes [#378](https://github.com/misospace/windowstead/issues/378)


### Performance Improvements

* **main:** cache event-drawer expanded-log text across event_rev bumps ([#371](https://github.com/misospace/windowstead/issues/371)) ([c98850a](https://github.com/misospace/windowstead/commit/c98850a55372717bc26250a3ba63c1b6eb1fe6aa)), closes [#361](https://github.com/misospace/windowstead/issues/361)


### Chores

* bump Godot toolchain to 4.7.1 ([#322](https://github.com/misospace/windowstead/issues/322)) ([71c3c53](https://github.com/misospace/windowstead/commit/71c3c5391f3c1be4874174835208566c6c9f5aa3))
* complete Godot toolchain bump from 4.2.2 to 4.7.1 ([#328](https://github.com/misospace/windowstead/issues/328)) ([2468a93](https://github.com/misospace/windowstead/commit/2468a938a93a55350feeeaa4c915f732cf8c3fc0)), closes [#314](https://github.com/misospace/windowstead/issues/314)
* **release:** reuse load-godot-toolchain for the four export jobs ([#386](https://github.com/misospace/windowstead/issues/386)) ([881a6a2](https://github.com/misospace/windowstead/commit/881a6a2c2cf3d99c1531b3faa9280ec311b27472)), closes [#384](https://github.com/misospace/windowstead/issues/384)
* **release:** verify export artifacts exist and are non-empty before upload ([#374](https://github.com/misospace/windowstead/issues/374)) ([c4eddd2](https://github.com/misospace/windowstead/commit/c4eddd2fcc7d83e8a806be17c827e76cb61a3605)), closes [#366](https://github.com/misospace/windowstead/issues/366)
* **scripts:** move prune-stale-branches.sh into scripts/bin/ ([#370](https://github.com/misospace/windowstead/issues/370)) ([5e1b71b](https://github.com/misospace/windowstead/commit/5e1b71bd257d6bc8ff3d1dd12acf9c9c7b9830d7)), closes [#360](https://github.com/misospace/windowstead/issues/360)
* update native loop settings ([#389](https://github.com/misospace/windowstead/issues/389)) ([f5fb6b5](https://github.com/misospace/windowstead/commit/f5fb6b594c0300334c20e5b41eb400946f6625b3))
* **workflows:** standardize GitHub App secret names to BOT_* ([#373](https://github.com/misospace/windowstead/issues/373)) ([4cd6399](https://github.com/misospace/windowstead/commit/4cd63996985f6c68b90b85d6e2d3bbd41d716790)), closes [#365](https://github.com/misospace/windowstead/issues/365)


### Documentation

* issue contract for the autonomous loop (template + AGENTS.md) ([#324](https://github.com/misospace/windowstead/issues/324)) ([35f11ef](https://github.com/misospace/windowstead/commit/35f11effc5dede21f89b3f5a04fbda3f7d7d3503))
* record the testing traps the loop learned ([#323](https://github.com/misospace/windowstead/issues/323)) ([aecf793](https://github.com/misospace/windowstead/commit/aecf793043816ab97a5e569ce1ef39294974da65))


### Refactors

* Replace deprecated % string formatting in game_state.gd print statements ([#304](https://github.com/misospace/windowstead/issues/304)) ([146f46a](https://github.com/misospace/windowstead/commit/146f46a7cfd9066f9e8ef20a4127d380ea13599a)), closes [#295](https://github.com/misospace/windowstead/issues/295)
* **settings:** place Focus Mode and Zoom widgets in main.tscn ([#369](https://github.com/misospace/windowstead/issues/369)) ([2fb15ea](https://github.com/misospace/windowstead/commit/2fb15eafa55ff30586ad9fe921b95181c5d8acce)), closes [#359](https://github.com/misospace/windowstead/issues/359)
* **theme:** extract dock theme/style construction into dock_theme.gd ([#368](https://github.com/misospace/windowstead/issues/368)) ([383c823](https://github.com/misospace/windowstead/commit/383c823c303ec6b541cced288c29139e1411f9a3)), closes [#358](https://github.com/misospace/windowstead/issues/358)
