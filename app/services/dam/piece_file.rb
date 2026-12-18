module Dam
  # A file that arrives in pieces, appended in order, so the size on disk is where the sender
  # resumes. Used by Dam::AssetUpload; hosts can use it for their own uploads in pieces. Keep
  # the folder on storage that every process handling the upload shares (the web and job
  # processes), also when finished files go to S3.
  class PieceFile
    attr_reader :path

    def initialize(path, byte_size:, max_piece:)
      @path = Pathname(path)
      @byte_size = byte_size
      @max_piece = max_piece
    end

    def received_bytes = path.size? || 0

    # Appends a piece that starts at offset. Returns :ok, :conflict (offset isn't where the
    # file ends; ask for received_bytes and go on from there) or :too_large. A piece cut off
    # on the way keeps what arrived.
    def append(io, offset:)
      path.dirname.mkpath
      File.open(path, File::RDWR | File::CREAT | File::BINARY, 0o600) do |file|
        file.flock(File::LOCK_EX)
        return :conflict unless file.size == offset

        limit = [ @max_piece, @byte_size - offset ].min
        file.seek(offset)
        copied = IO.copy_stream(io, file, limit + 1)
        if copied > limit
          file.truncate(offset)
          return :too_large
        end
      end
      :ok
    end

    def complete? = received_bytes == @byte_size

    # When a piece last arrived: abandoned uploads are found by this.
    def last_piece_at = path.exist? ? path.mtime : nil

    def delete = FileUtils.rm_f(path)
  end
end
