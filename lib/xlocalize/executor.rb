require 'xlocalize/webtranslateit'
require 'colorize'
require 'nokogiri'
require 'cfpropertylist'

module Xlocalize
  class Executor

    def locale_file_name(locale)
      return "#{locale}.xliff"
    end

    def export_master(wti, project, target, excl_prefix, master_lang, discard_plurals)
      master_file_name = locale_file_name(master_lang)
      
      system "xcodebuild -exportLocalizations -localizationPath ./ -project #{project}"
      purelyze(master_file_name, target, excl_prefix, discard_plurals)

      # Pushing master file to WebtranslateIt
      begin
        puts "Uploading master file to WebtranslateIt"
        File.open(master_file_name, "r") {|file|
          wti.push_master(file)
          puts "Done.".green
        }
      rescue => err
        puts err.to_s.red
      end if !wti.nil?
    end

    def purelyze(locale_file_name, target, excl_prefix, discard_plurals)
      target_prefix = "#{target}/"
      doc = Nokogiri::XML(open(locale_file_name))

      puts "Removing all files not matching required targets"
      doc.xpath("//xmlns:file").each { |node|
        fname = node["original"]
        node.remove if !fname.start_with?(target_prefix) || !fname.include?(".lproj/")

        if discard_plurals
          plural_keys = all_keys_in_stringsdict(fname)
          if plural_keys.count > 0
            node.xpath("//xmlns:trans-unit").each { |node|
              id = node["id"]
              if plural_keys.include?(id)
                puts "#{fname}: removing #{id}"
                node.remove
              end
            }
          end 
        end
      }

      puts "Removing trans-unit's having reserverd prefix in their sources"
      doc.xpath("//xmlns:source").each { |node|
        node.parent.remove if node.content.start_with?(excl_prefix)
      }

      puts "Removing all files having no trans-unit elements after removal"
      doc.xpath("//xmlns:body").each { |node|
        node.parent.remove if node.elements.count == 0
      }

      puts "Writing modified XLIFF file to #{locale_file_name}"
      File.open(locale_file_name, "w") {|file| file.write(doc.to_xml) }
    end

    def download(wti, locales)
      begin
        locales.each do |locale|
          puts "Downloading localized file for #{locale} translation"
          File.open("#{locale}.xliff", "w") {|file|
            wti.pull(file, locale)
            puts "Done.".green
          }
        end
      rescue => err
        puts err.to_s.red
      end
    end

    def stringsdict_filename(strings_filename)
      return strings_filename + "dict"
    end

    def read_stringsdict(file_name)
      data = File.new(file_name).read
      data.force_encoding('UTF-8') if data.respond_to?(:force_encoding)
      file = CFPropertyList::List.new(:data => data)
      return CFPropertyList.native_types(file.value)
    end

    def all_keys_in_stringsdict(strings_file_name)
      begin
        file_name = stringsdict_filename(strings_file_name)
        stringsdict = read_stringsdict(file_name)
        puts "#{file_name} found with #{stringsdict.count} keys"
        return stringsdict.keys
      rescue   
        puts "#{strings_file_name}.dict not found"
        return []
      end 
    end

    def update_stringsdict(file_name, key, translation_data)
      begin
        # Ignore everything that doesn't look like ruby hash string
        unless translation_data.start_with?("{\"")
          return false
        end
        # Convert ruby hash string to proper object
        new_translations = JSON.parse translation_data.gsub('=>', ':')
      rescue JSON::ParserError => e  
        return false
      end 

      begin
        stringsdict = read_stringsdict(file_name)
      rescue   
        puts "Plurals: Could not find file #{file_name} for key #{key}".yellow
        return false
      end 

      # Get values with this translation key
      current_values = stringsdict[key]
      
      updated_values = 0
      new_translations.each do |translation_key, value|
        current_values.each do |key, entry|
          if entry.is_a?(Hash) # If entry is a hash, this is the actual translation
            if entry[translation_key] != value
              updated_values += 1
              entry[translation_key] = value
            end
          end
        end
      end

      if updated_values > 0
        # Write updated stringsdict plist back
        result = CFPropertyList::List.new
        result.value = CFPropertyList.guess(stringsdict)
        result.save(file_name, CFPropertyList::List::FORMAT_XML)

        doc = Nokogiri::XML(open(file_name))
        pretty_string = doc.to_xml(:indent => 4, :encoding => 'UTF-8')
        File.open(file_name, 'w') { |file| file.write(pretty_string) }
      end

      return true
    end

    def import(locales)
      locales.each do |locale|
        doc = Nokogiri::XML(open("#{locale}.xliff"))

        doc.xpath("//xmlns:file").each { |node|
          file_name = node["original"]
          parts = file_name.split('/')
          name = ""
          parts.each_with_index {|part, idx|
            name += "/" if idx > 0
            if part.end_with?(".lproj")
              name += "#{locale}.lproj"
            elsif idx+1 == parts.count
              # TODO: join all parts till the last '.'
              name += "#{part.split('.')[0]}.strings"
            else
              name += part
            end
          }

          # We try to look for stringsdict file with the same name as strings file
          stringsdict_name = stringsdict_filename(name)
          File.open(name, "w") {|file|
            (node > "body > trans-unit").each {|trans_unit|
              key = trans_unit["id"]
              
              target = (trans_unit > "target").text

              stringsdict_found = update_stringsdict(stringsdict_name, key, target)
              if !stringsdict_found 
                note = (trans_unit > "note").text
                note = "(No Commment)" if note.length <= 0
              
                file.write "/* #{note} */\n"
                file.write "\"#{key}\" = #{target.inspect};\n\n"
              end
            }
          }
        }
      end
    end
  end
end
