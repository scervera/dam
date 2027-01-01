# Small design files, built here so that no real documents are kept in the repository.
module DesignFiles
  module_function

  def picture(extension, width: 30, height: 20)
    (Vips::Image.black(width, height) + [ 255, 0, 0 ]).cast(:uchar).copy(interpretation: :srgb).write_to_buffer(extension)
  end

  # A Photoshop document with only its merged picture: uncompressed, all red.
  def psd(width: 60, height: 40)
    "8BPS".b + [ 1 ].pack("n") + "\0".b * 6 + [ 3, height, width, 8, 3 ].pack("nNNnn") + [ 0, 0, 0 ].pack("NNN") + [ 0 ].pack("n") +
      "\xFF".b * (width * height) + "\0".b * (width * height * 2)
  end

  # One page of 100 x 50 points with a red rectangle on its left half.
  def pdf
    drawing = "1 0 0 rg 0 0 50 50 re f"
    objects = [ "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1>>",
                "<</Type/Page/Parent 2 0 R/MediaBox[0 0 100 50]/Contents 4 0 R/Resources<<>>>>",
                "<</Length #{drawing.bytesize}>>stream\n#{drawing}\nendstream" ]
    body = +"%PDF-1.5\n"
    offsets = objects.each_with_index.map { |object, i| body.bytesize.tap { body << "#{i + 1} 0 obj#{object}endobj\n" } }
    xref = body.bytesize
    body << "xref\n0 5\n0000000000 65535 f \n" << offsets.map { |offset| format("%010d 00000 n \n", offset) }.join
    body << "trailer<</Size 5/Root 1 0 R>>\nstartxref\n#{xref}\n%%EOF\n"
  end

  def xmp(jpeg = picture(".jpg"))
    <<~XML
      <?xpacket begin="\uFEFF" id="W5M0MpCehiHzreSzNTczkc9d"?>
      <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:xmpTPg="http://ns.adobe.com/xap/1.0/t/pg/" xmlns:xmpGImg="http://ns.adobe.com/xap/1.0/g/img/">
      <xmp:PageInfo><rdf:Seq><rdf:li rdf:parseType="Resource"><xmpTPg:PageNumber>1</xmpTPg:PageNumber>
      <xmpGImg:format>JPEG</xmpGImg:format><xmpGImg:image>#{Base64.strict_encode64(jpeg)}</xmpGImg:image>
      </rdf:li></rdf:Seq></xmp:PageInfo></rdf:Description></rdf:RDF></x:xmpmeta>
      <?xpacket end="r"?>
    XML
  end

  # An InDesign database of two master pages, followed by the XMP object.
  def indd
    master = [ "0606EDF5D81D46E5BD31EFE7FE74B71D" ].pack("H*") + "DOCUMENT".b + "\x01".b
    master = master.ljust(264, "\0".b) + [ 1 ].pack("Q<")
    master = (master.ljust(280, "\0".b) + [ 2 ].pack("V")).ljust(4096, "\0".b)
    data = [ xmp.bytesize ].pack("V") + xmp.b
    master * 2 + [ "DE39397951884B6C8E63EEF8AEE0DD38" ].pack("H*") + [ 1, 1, data.bytesize, 0 ].pack("V4") + data
  end

  def zip(entries)
    Zip::OutputStream.write_buffer { |io| entries.each { |name, bytes| io.put_next_entry(name); io.write(bytes) } }.string
  end

  def idml = zip("mimetype" => "application/vnd.adobe.indesign-idml-package", "META-INF/metadata.xml" => xmp)
  def pixelmator = zip("metadata.info" => "x", "QuickLook/Icon.webp" => "x", "QuickLook/Thumbnail.webp" => picture(".webp"))
  def eps = "%!PS-Adobe-3.0 EPSF-3.0\n%%BoundingBox: 0 0 10 10\n%%EOF\n"
end
