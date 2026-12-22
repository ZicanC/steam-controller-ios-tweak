// The editor is part of the test app and of the tweak, and both can be in one process (the
// test app started from LiveContainer with the tweak). The Objective-C runtime knows classes
// by name only, so the tweak's copies get names of their own. Every class in Editor/ has to
// be listed here; `make test` compares the class names of the two builds.

#ifndef SC_EDITOR_NAMES_H
#define SC_EDITOR_NAMES_H

#ifdef SC_IN_TWEAK
#define SCOption                    SCTweakOption
#define SCOptionSection             SCTweakOptionSection
#define SCLayoutTemplate            SCTweakLayoutTemplate
#define SCTweakSettings             SCTweakSettingsInGame
#define SCSettingGroup              SCTweakSettingGroup
#define SCRow                       SCTweakRow
#define SCFormSection               SCTweakFormSection
#define SCFormController            SCTweakFormController
#define SCArrangedCell              SCTweakArrangedCell
#define SCValueCell                 SCTweakValueCell
#define SCSliderCell                SCTweakSliderCell
#define SCViewCell                  SCTweakViewCell
#define SCEditor                    SCTweakEditor
#define SCEditorHost                SCTweakEditorHost
#define SCEditorPage                SCTweakEditorPage
#define SCHomePage                  SCTweakHomePage
#define SCTemplatesPage             SCTweakTemplatesPage
#define SCSourcesPage               SCTweakSourcesPage
#define SCSourceSettingsPage        SCTweakSourceSettingsPage
#define SCChoicePage                SCTweakChoicePage
#define SCOptionsPage               SCTweakOptionsPage
#define SCTargetsPage               SCTweakTargetsPage
#define SCCommandPage               SCTweakCommandPage
#define SCTimingPage                SCTweakTimingPage
#define SCTimelineView              SCTweakTimelineView
#define SCSurfaceView               SCTweakSurfaceView
#define SCSetsPage                  SCTweakSetsPage
#define SCSetPage                   SCTweakSetPage
#define SCLayerPage                 SCTweakLayerPage
#define SCControlsPage              SCTweakControlsPage
#define SCSwitchesPage              SCTweakSwitchesPage
#define SCImportPage                SCTweakImportPage
#endif

#endif
