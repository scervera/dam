# Draws a Photoshop file or the first page of a PDF as a PNG. Dam::DesignFile runs this in a
# process of its own: libvips's loaders for these formats aren't made for untrusted files, so
# the app keeps them blocked, and a file that crashes or hangs them only costs this process.
#
#   ruby render_page.rb photoshop|pdf SOURCE OUTPUT SIZE
#
# DAM_RENDER_NICE lowers its CPU priority (19 is the lowest), before libvips starts its threads.
Process.setpriority(Process::PRIO_PROCESS, 0, Integer(ENV["DAM_RENDER_NICE"])) if ENV["DAM_RENDER_NICE"]

require "vips"

kind, source, output, size = ARGV
size = Integer(size)

image =
  case kind
  when "photoshop"
    Vips::Image.magickload(source).thumbnail_image(size, height: size, size: :down, export_profile: "srgb")
  when "pdf"
    # Drawn at the size asked for, however small the page is, on white like a PDF reader does.
    page = Vips::Image.pdfload(source)
    page = Vips::Image.pdfload(source, scale: size.fdiv([ page.width, page.height, 1 ].max))
    page.has_alpha? ? page.flatten(background: [ 255, 255, 255 ]) : page
  else
    abort "Unknown kind: #{kind}"
  end

image.write_to_file(output)
