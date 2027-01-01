require "open3"
require "rbconfig"
require "zip"

# Pixelmator leaves the dates of its archives' entries empty.
Zip.warn_invalid_date = false

module Dam
  # Photoshop, Illustrator, InDesign, Pixelmator, EPS and PDF files: which types they are, and a
  # picture of their contents to make the thumbnail and preview from.
  #
  # Photoshop and PDF-compatible Illustrator files are drawn from their contents. No free
  # software draws InDesign or Pixelmator documents, so for those (and as a fallback for the
  # others) it's the preview the program saved inside the file, which can be small.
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

    PIXELMATOR_SIGNATURES = [ "PK\x03\x04".b, "PXMDMETA".b ].freeze

    # Environment for the drawing process: none of the app's secrets, and limits for ImageMagick.
    PASSED_ENV = %w[PATH HOME TMPDIR LANG LC_ALL LD_LIBRARY_PATH DYLD_LIBRARY_PATH DYLD_FALLBACK_LIBRARY_PATH].freeze
    MAGICK_LIMITS = { "MAGICK_MEMORY_LIMIT" => "512MiB", "MAGICK_MAP_LIMIT" => "1GiB", "MAGICK_DISK_LIMIT" => "4GiB" }.freeze

    module_function

    def design?(content_type) = TYPES.include?(content_type.to_s)

    # Types whose thumbnail and preview come from picture_of.
    def pictured?(content_type) = design?(content_type) || content_type.to_s == PDF

    # Whether the start of a file is that of a Pixelmator document (.pxd is also the extension
    # of Cython source files).
    def pixelmator?(head) = PIXELMATOR_SIGNATURES.any? { |signature| head.to_s.b.start_with?(signature) }

    # A Tempfile with a picture of the file at path, in a format libvips reads; nil when it
    # can't be drawn and has no preview inside. The caller unlinks it. With background, drawing
    # runs at the lowest CPU priority.
    def picture_of(path, content_type, background: false)
      case content_type.to_s
      when PHOTOSHOP then (render("photoshop", path, background) if starts_with?(path, "8BPS")) || embedded(path, PHOTOSHOP)
      when PDF then render("pdf", path, background) if starts_with?(path, "%PDF")
      when ILLUSTRATOR then (render("pdf", path, background) if starts_with?(path, "%PDF")) || embedded(path, ILLUSTRATOR)
      when PIXELMATOR then quick_look(path)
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

    # Pixelmator keeps a picture of the document for Finder.
    def quick_look(path)
      Zip::File.open(path.to_s) do |zip|
        entry = zip.entries.select { |candidate| candidate.name.match?(QUICK_LOOK) }
                   .min_by { |candidate| candidate.name.match?(/preview/i) ? 0 : 1 }
        bytes = read_entry(entry)
        return tempfile(bytes) if bytes
      end
      nil
    rescue Zip::Error => e
      Rails.logger.warn "Couldn't read the Pixelmator file: #{e.message}"
      nil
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

    private_class_method :starts_with?, :render, :wait_for, :embedded, :quick_look, :idml_preview, :read_entry, :tempfile
  end
end
