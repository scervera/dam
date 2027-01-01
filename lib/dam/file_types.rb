require "marcel"

# File types that Marcel doesn't know (or knows by fewer extensions). Pixelmator has no
# registered type: both its formats (Pixelmator Pro's .pxd and the older .pxm) are zip archives.
Marcel::MimeType.extend "image/x-pixelmator", extensions: %w[pxd pxm], parents: "application/zip"
Marcel::MimeType.extend "application/illustrator", extensions: %w[ai ait], parents: "application/pdf"
Marcel::MimeType.extend "application/x-adobe-indesign", extensions: %w[indd indt]

# ePub files whose "mimetype" entry doesn't come first look like any zip archive.
Marcel::MimeType.extend "application/epub+zip", extensions: %w[epub], parents: "application/zip"

# Office documents saved with a password, and some old .doc files, are OLE containers that
# Marcel can't look into. Their extension tells what they are.
%w[
  application/msword
  application/vnd.openxmlformats-officedocument.wordprocessingml.document
  application/vnd.openxmlformats-officedocument.wordprocessingml.template
  application/vnd.openxmlformats-officedocument.spreadsheetml.sheet
  application/vnd.openxmlformats-officedocument.spreadsheetml.template
  application/vnd.openxmlformats-officedocument.presentationml.presentation
  application/vnd.openxmlformats-officedocument.presentationml.template
  application/vnd.openxmlformats-officedocument.presentationml.slideshow
].each { |type| Marcel::MimeType.extend type, parents: "application/x-ole-storage" }
