#include "chrome/browser/ui/webui/whister/whister_settings_ui.h"

#include <memory>

#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/ui/webui/whister/whister_settings_handler.h"
#include "chrome/grit/browser_resources.h"
#include "content/public/browser/web_ui.h"
#include "content/public/browser/web_ui_data_source.h"
#include "services/network/public/mojom/content_security_policy.mojom.h"

namespace whister {

namespace {

void AddSource(content::WebUI* web_ui, const char* host, int html_id) {
  content::WebUIDataSource* source =
      content::WebUIDataSource::CreateAndAdd(Profile::FromWebUI(web_ui), host);
  source->SetDefaultResource(html_id);
  source->AddResourcePath("settings.css", IDR_WHISTER_SETTINGS_CSS);
  source->AddResourcePath("settings.js", IDR_WHISTER_SETTINGS_JS);
  source->AddResourcePath("whister-logo.png", IDR_WHISTER_NEW_TAB_LOGO);
  if (html_id == IDR_WHISTER_SETUP_HTML) {
    source->AddResourcePath("whister-setup-logo.png", IDR_WHISTER_SETUP_LOGO);
    source->AddResourcePath("browser-logos/chrome.svg",
                            IDR_WHISTER_SETUP_BROWSER_CHROME);
    source->AddResourcePath("browser-logos/firefox.svg",
                            IDR_WHISTER_SETUP_BROWSER_FIREFOX);
    source->AddResourcePath("browser-logos/edge.svg",
                            IDR_WHISTER_SETUP_BROWSER_EDGE);
    source->AddResourcePath("browser-logos/brave.svg",
                            IDR_WHISTER_SETUP_BROWSER_BRAVE);
    source->AddResourcePath("browser-logos/helium.svg",
                            IDR_WHISTER_SETUP_BROWSER_HELIUM);
    source->AddResourcePath("browser-logos/vivaldi.svg",
                            IDR_WHISTER_SETUP_BROWSER_VIVALDI);
    source->AddResourcePath("browser-logos/opera.svg",
                            IDR_WHISTER_SETUP_BROWSER_OPERA);
    source->AddResourcePath("browser-logos/opera-gx.svg",
                            IDR_WHISTER_SETUP_BROWSER_OPERA_GX);
    source->AddResourcePath("fonts/dm-sans-latin.woff2",
                            IDR_WHISTER_SETUP_FONT_DM_SANS);
    source->AddResourcePath("fonts/space-grotesk-latin.woff2",
                            IDR_WHISTER_SETUP_FONT_SPACE_GROTESK);
    // Setup is a chrome:// WebUI page. Keep bundled logos and fonts on this
    // origin. data: is allowed only so a Windows executable icon can be shown.
    source->OverrideContentSecurityPolicy(
        network::mojom::CSPDirectiveName::ImgSrc, "img-src 'self' data:;");
    source->OverrideContentSecurityPolicy(
        network::mojom::CSPDirectiveName::FontSrc, "font-src 'self';");
  }
  web_ui->AddMessageHandler(std::make_unique<WhisterSettingsHandler>());
}

void AddNewTabSource(content::WebUI* web_ui) {
  content::WebUIDataSource* source = content::WebUIDataSource::CreateAndAdd(
      Profile::FromWebUI(web_ui), "whister-newtab");
  source->SetDefaultResource(IDR_WHISTER_NEW_TAB_HTML);
  source->AddResourcePath("style.css", IDR_WHISTER_NEW_TAB_CSS);
  source->AddResourcePath("app.js", IDR_WHISTER_NEW_TAB_JS);
  source->AddResourcePath("whister-logo.png", IDR_WHISTER_NEW_TAB_LOGO);
  web_ui->AddMessageHandler(std::make_unique<WhisterSettingsHandler>());
}

}  // namespace

WhisterSettingsUI::WhisterSettingsUI(content::WebUI* web_ui)
    : content::WebUIController(web_ui) {
  AddSource(web_ui, "whister-settings", IDR_WHISTER_SETTINGS_HTML);
}

WhisterSettingsUI::~WhisterSettingsUI() = default;

WEB_UI_CONTROLLER_TYPE_IMPL(WhisterSettingsUI)

WhisterSetupUI::WhisterSetupUI(content::WebUI* web_ui)
    : content::WebUIController(web_ui) {
  AddSource(web_ui, "whister-setup", IDR_WHISTER_SETUP_HTML);
}

WhisterSetupUI::~WhisterSetupUI() = default;

WEB_UI_CONTROLLER_TYPE_IMPL(WhisterSetupUI)

WhisterNewTabUI::WhisterNewTabUI(content::WebUI* web_ui)
    : content::WebUIController(web_ui) {
  AddNewTabSource(web_ui);
}

WhisterNewTabUI::~WhisterNewTabUI() = default;

WEB_UI_CONTROLLER_TYPE_IMPL(WhisterNewTabUI)

}  // namespace whister
