require "marcel"

# Design file types that Marcel doesn't know (or knows by fewer extensions). Pixelmator has no
# registered type: both its formats (Pixelmator Pro's .pxd and the older .pxm) are zip archives.
Marcel::MimeType.extend "image/x-pixelmator", extensions: %w[pxd pxm], parents: "application/zip"
Marcel::MimeType.extend "application/illustrator", extensions: %w[ai ait], parents: "application/pdf"
Marcel::MimeType.extend "application/x-adobe-indesign", extensions: %w[indd indt]
