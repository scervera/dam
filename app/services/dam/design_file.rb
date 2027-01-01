require "open3"
require "rbconfig"
require "zip"

# Pixelmator leaves the dates of its archives' entries empty.
Zip.warn_invalid_date = false

module Dam
  # Photoshop, Illustrator, InDesign, Pixelmator, EPS, PDF, ePub, Pages, Numbers, Keynote and
  # Office files: which types they are, and a picture of their contents to make the thumbnail
  # and preview from.
  #
  # Photoshop and PDF-compatible Illustrator files are drawn from their contents. No free
  # software draws InDesign or Pixelmator documents, so for those (and as a fallback for the
  # others) it's the preview the program saved inside the file, which can be small. The same
  # goes for Pages, Numbers and Keynote; Office files rarely have one. An ePub has its cover.
  module DesignFile
    PHOTOSHOP = "image/vnd.adobe.photoshop".freeze
    PIXELMATOR = "image/x-pixelmator".freeze
    ILLUSTRATOR = "application/illustrator".freeze
    INDESIGN = "application/x-adobe-indesign".freeze
    IDML = "application/vnd.adobe.indesign-idml-package".freeze
    EPS = "application/postscript".freeze
    PDF = "application/pdf".freeze

    # Images to people (filters, tags, faces), but not files that a browser, the image editor
    # or a watermark can work with.
    IMAGE_TYPES = [ PHOTOSHOP, PIXELMATOR ].freeze
    DOCUMENT_TYPES = [ ILLUSTRATOR, INDESIGN, IDML, EPS ].freeze
    TYPES = (IMAGE_TYPES + DOCUMENT_TYPES).freeze

    PAGES = "application/vnd.apple.pages".freeze
    NUMBERS = "application/vnd.apple.numbers".freeze
    KEYNOTE = "application/vnd.apple.keynote".freeze
    IWORK_TYPES = [ PAGES, NUMBERS, KEYNOTE ].freeze
    EPUB = "application/epub+zip".freeze
    # Documents, templates and slideshows; not those with macros.
    OFFICE_TYPES = %w[
      wordprocessingml.document wordprocessingml.template spreadsheetml.sheet spreadsheetml.template
      presentationml.presentation presentationml.template presentationml.slideshow
    ].map { |kind| "application/vnd.openxmlformats-officedocument.#{kind}".freeze }.freeze

    # Longest side of a drawn picture, in pixels: the size of a preview.
    RENDER_SIZE = 1920
    RENDER_TIMEOUT = 120
    # Drawing in the background gives way to other processes, so it gets longer on the clock
    # (its CPU time has the same limit), and uses one thread.
    BACKGROUND_TIMEOUT = 600
    BACKGROUND_ENV = { "DAM_RENDER_NICE" => "19", "VIPS_CONCURRENCY" => "1" }.freeze
    # Largest embedded preview (or IDML metadata) read, whatever the archive says its size is.
    MAX_EMBEDDED_BYTES = 64.megabytes

    # Embedded previews, by the names ExifTool gives them, best first.
    EMBEDDED_TAGS = {
      PHOTOSHOP => %w[PhotoshopThumbnail],
      ILLUSTRATOR => %w[ThumbnailImage PageImage],
      INDESIGN => %w[PageImage ThumbnailImage],
      IDML => %w[PageImage ThumbnailImage],
      EPS => %w[TIFFPreview PhotoshopThumbnail ThumbnailImage]
    }.freeze

    QUICK_LOOK = %r{\AQuickLook/(Preview|Thumbnail)\.(webp|tiff?|png|jpe?g)\z}i

    IWORK_PICTURE = %r{\A(preview|QuickLook/Thumbnail)\.(jpe?g|png)\z}i
    OFFICE_PICTURE = %r{\AdocProps/thumbnail\.(jpe?g|png)\z}i
    EPUB_PICTURE = %r{\Aimage/(jpeg|jpg|png|gif|webp)\z}i

    ZIP_SIGNATURE = "PK\x03\x04".b
    PIXELMATOR_SIGNATURES = [ ZIP_SIGNATURE, "PXMDMETA".b ].freeze

    # Environment for the drawing process: none of the app's secrets, and limits for ImageMagick.
    PASSED_ENV = %w[PATH HOME TMPDIR LANG LC_ALL LD_LIBRARY_PATH DYLD_LIBRARY_PATH DYLD_FALLBACK_LIBRARY_PATH].freeze
    MAGICK_LIMITS = { "MAGICK_MEMORY_LIMIT" => "512MiB", "MAGICK_MAP_LIMIT" => "1GiB", "MAGICK_DISK_LIMIT" => "4GiB" }.freeze

    module_function

    def design?(content_type) = TYPES.include?(content_type.to_s)

    # Types whose thumbnail and preview come from picture_of.
    def pictured?(content_type) = design?(content_type) || [ PDF, EPUB, *IWORK_TYPES, *OFFICE_TYPES ].include?(content_type.to_s)

    # Types known only by a file's extension, which other files have too: .pxd is also Cython
    # source, and .key a private key. True when the start of the file isn't that of such a document.
    def impostor?(head, content_type)
      case content_type.to_s
      when PIXELMATOR then !pixelmator?(head)
      when EPUB, *IWORK_TYPES then !head.to_s.b.start_with?(ZIP_SIGNATURE)
      else false
      end
    end

    def pixelmator?(head) = PIXELMATOR_SIGNATURES.any? { |signature| head.to_s.b.start_with?(signature) }

    # A Tempfile with a picture of the file at path, in a format libvips reads; nil when it
    # can't be drawn and has no preview inside. The caller unlinks it. With background, drawing
    # runs at the lowest CPU priority.
    def picture_of(path, content_type, background: false)
      case content_type.to_s
      when PHOTOSHOP then (render("photoshop", path, background) if starts_with?(path, "8BPS")) || embedded(path, PHOTOSHOP)
      when PDF then render("pdf", path, background) if starts_with?(path, "%PDF")
      when ILLUSTRATOR then (render("pdf", path, background) if starts_with?(path, "%PDF")) || embedded(path, ILLUSTRATOR)
      when PIXELMATOR then archived_picture(path, QUICK_LOOK)
      when *IWORK_TYPES then archived_picture(path, IWORK_PICTURE)
      when *OFFICE_TYPES then archived_picture(path, OFFICE_PICTURE)
      when EPUB then epub_cover(path)
      when IDML then idml_preview(path)
      when INDESIGN, EPS then embedded(path, content_type.to_s)
      end
    end

    def starts_with?(path, signature) = File.binread(path, signature.bytesize) == signature.b

    def render(kind, path, background)
      output = Tempfile.new([ "design", ".png" ], binmode: true)
      output.close
      log = Tempfile.new("design-log")
      timeout = background ? BACKGROUND_TIMEOUT : RENDER_TIMEOUT
      env = ENV.to_h.slice(*PASSED_ENV).merge(MAGICK_LIMITS, "RUBYLIB" => $LOAD_PATH.map(&:to_s).join(File::PATH_SEPARATOR))
      env.merge!(BACKGROUND_ENV) if background
      pid = Process.spawn(env, RbConfig.ruby, "--disable=gems", Dam::Engine.root.join("lib/dam/render_page.rb").to_s,
                          kind, path.to_s, output.path, RENDER_SIZE.to_s,
                          unsetenv_others: true, in: File::NULL, out: log.path, err: [ log.path, "a" ], rlimit_cpu: RENDER_TIMEOUT)
      status = wait_for(pid, timeout)
      return output if status&.success? && File.size?(output.path)

      reason = status ? File.read(log.path, 1000).to_s.scrub.lines.first&.strip : "took more than #{timeout} seconds"
      Rails.logger.warn "Couldn't draw the #{kind} file: #{reason || status}"
      output.unlink
      nil
    ensure
      log&.close!
    end

    # The process's status, or nil after stopping it for taking too long.
    def wait_for(pid, timeout)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        _, status = Process.wait2(pid, Process::WNOHANG)
        return status if status
        break if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        sleep 0.05
      end
      Process.kill("KILL", pid)
      Process.wait(pid)
      nil
    end

    def embedded(path, content_type)
      EMBEDDED_TAGS.fetch(content_type).each do |tag|
        bytes, = Open3.capture2(MiniExiftool.command, "-b", "-#{tag}", path.to_s, binmode: true, err: File::NULL)
        return tempfile(bytes) if bytes.present?
      end
      nil
    end

    # The picture of the document that Pixelmator, Apple's and Microsoft's programs save in its
    # archive, for Finder and Explorer. One called preview is larger than one called thumbnail.
    def archived_picture(path, names)
      Zip::File.open(path.to_s) do |zip|
        entry = zip.entries.select { |candidate| candidate.name.match?(names) }
                   .min_by { |candidate| candidate.name.match?(/preview/i) ? 0 : 1 }
        bytes = read_entry(entry)
        return tempfile(bytes) if bytes
      end
      nil
    rescue Zip::Error => e
      Rails.logger.warn "Couldn't read the document's archive: #{e.message}"
      nil
    end

    # The cover image, which the book's package file names: by a property (ePub 3), by a meta
    # element (ePub 2), or only by what it's called.
    def epub_cover(path)
      Zip::File.open(path.to_s) do |zip|
        container = xml_entry(zip, "META-INF/container.xml")
        package_path = container&.at_css("rootfile[full-path]")&.[]("full-path")
        package = xml_entry(zip, package_path) if package_path
        next unless package

        images = package.css("manifest > item").select { |item| item["media-type"].to_s.match?(EPUB_PICTURE) }
        named = package.at_css("metadata > meta[name=cover]")&.[]("content")
        cover = images.find { |item| item["properties"].to_s.split.include?("cover-image") } ||
                images.find { |item| named && item["id"] == named } ||
                images.find { |item| "#{item['id']} #{File.basename(item['href'].to_s)}".match?(/cover/i) }
        next unless cover

        name = Pathname.new(package_path).dirname.join(CGI.unescapeURIComponent(cover["href"].to_s)).cleanpath.to_s
        bytes = read_entry(zip.find_entry(name))
        return tempfile(bytes) if bytes
      end
      nil
    rescue Zip::Error => e
      Rails.logger.warn "Couldn't read the ePub file: #{e.message}"
      nil
    end

    def xml_entry(zip, name)
      bytes = read_entry(zip.find_entry(name))
      Nokogiri::XML(bytes).remove_namespaces! if bytes
    end

    # IDML keeps its page previews in the XMP metadata, as InDesign does.
    def idml_preview(path)
      xmp = Zip::File.open(path.to_s) { |zip| read_entry(zip.find_entry("META-INF/metadata.xml")) }
      return unless xmp

      file = tempfile(xmp, ".xmp")
      embedded(file.path, IDML)
    rescue Zip::Error => e
      Rails.logger.warn "Couldn't read the IDML file: #{e.message}"
      nil
    ensure
      file&.unlink
    end

    def read_entry(entry)
      bytes = entry&.get_input_stream { |io| io.read(MAX_EMBEDDED_BYTES + 1) }
      bytes if bytes.present? && bytes.bytesize <= MAX_EMBEDDED_BYTES
    end

    def tempfile(bytes, extension = "")
      file = Tempfile.new([ "design", extension ], binmode: true)
      file.write(bytes)
      file.close
      file
    end

    private_class_method :starts_with?, :render, :wait_for, :embedded, :archived_picture, :epub_cover, :xml_entry,
                         :idml_preview, :read_entry, :tempfile
  end
end
