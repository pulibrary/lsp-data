# frozen_string_literal: true

require_relative '../lib/lsp-data'
require 'csv'

input_dir = ENV.fetch('DATA_INPUT_DIR', nil)
output_dir = ENV.fetch('DATA_OUTPUT_DIR', nil)
date = Time.new.strftime('%Y-%m-%d')
record_writer = MARC::XMLWriter.new("#{output_dir}/zhonghua_records_#{date}.marcxml")
report_writer = File.open("#{output_dir}/zhonghua_report_#{date}.txt", 'w')
csv = CSV.open("#{input_dir}/zhonghua_list.csv", 'r', headers: true)
conn = nil
collections = {}
csv.each do |row|
  next if row['Existing MMS ID'][0] == '9'

  tracking_id = row['标准编号']
  isbn = tracking_id =~ /^ISBN/ ? tracking_id.sub(/^ISBN /, '') : nil
  url = row['URL'].gsub(%r{^https?://(.*)$}, '\1')
  alternate_url_key = row['唯一标识符'] =~ /^ZHB/ ? row['唯一标识符'] : nil
  main_title = row['题名']
  series_title = row['其他题名信息'] || nil
  component_title = nil
  if series_title =~ /^\*/
    component_title = main_title
    main_title = series_title.sub(/^\*/, '')
    series_title = nil
  end
  unless collections.key?(tracking_id)
    collections[tracking_id] = { main_title: main_title, series_title: series_title, isbn: isbn, components: [] }
  end
  collections[tracking_id][:components] << { title: component_title, url: url,
                                             alternate_url_key: alternate_url_key }.compact
end

processed = 0
$stderr.print "#{collections.length} records total\n"
collections.each do |tracking_id, title_info|
  $stderr.print "#{processed + 1}: #{tracking_id}\n"
  if (processed % 1_000).zero? || conn.nil?
    conn = Z3950Connection.new(host: OCLC_Z3950_ENDPOINT, database_name: OCLC_Z3950_DATABASE_NAME,
                               credentials: { user: OCLC_Z3950_USER, password: OCLC_Z3950_PASSWORD })
  end

  zhonghua_record = ZhonghuaRecord.new(title_info: title_info, conn: conn)
  transformed_record = zhonghua_record.transformed_record
  if transformed_record
    oclc_no = transformed_record['935']['a']
    report_writer.write("#{tracking_id}\t#{oclc_no}\n")
    record_writer.write(transformed_record)
  else
    report_writer.write("#{tracking_id}\tNOT FOUND\n")
  end
  processed += 1
end
record_writer.close
report_writer.close
