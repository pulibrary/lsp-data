# frozen_string_literal: true

require_relative '../lib/lsp-data'
require 'csv'

def get_user(conn:, api_key:, primary_identifier:)
  response = conn.get do |req|
    req.url "almaws/v1/users/#{primary_identifier}"
    req.headers['Content-Type'] = 'application/json'
    req.headers['Accept'] = 'application/json'
    req.params['apikey'] = api_key
  end
  parse_api_response(response)
end

def expired_role?(expiry_date)
  return false unless expiry_date

  parts = expiry_date.split('-')
  day = parts[2].gsub(/[^0-9]/, '')
  date = Time.new(parts[0].to_i, parts[1].to_i, day.to_i)
  (date <=> Time.now) == -1
end

def full_name(user)
  [user[:last_name], user[:first_name]].join(', ')
end

def output_user_info(file:, user:)
  file.write("#{user[:peoplesoft_status]}\t#{user[:last_name]}\t#{user[:first_name]}\t")
  file.write("#{full_name(user)}\t#{user[:user_id]}\t")
end

### `user` is a hash with :first_name, :last_name, :user_id, and :peoplesoft_status
def output_no_task_roles(file:, user:, role:)
  if role[:parameters].empty?
    output_user_info(file: file, user: user)
    file.puts("#{role[:role]}\t#{role[:scope]}")
  else
    role[:parameters].each do |parameter|
      output_user_info(file: file, user: user)
      file.puts("#{role[:role]}\t#{parameter['value']['desc']}")
    end
  end
end

# `task` has keys of name: and tab:
# `role` has keys of name: and scope:
def output_task_roles(file:, user:, role:, task:)
  if role[:parameters].empty?
    role_info = { name: role[:role], scope: role[:scope] }
    output_task(file: file, user: user, task: task, role: role)
  else
    role[:parameters].each do |parameter|
      role_info = { name: role[:role], scope: parameter['value']['desc'] }
      output_task(file: file, user: user, task: task, role: role_info)
    end
  end
end

def output_task(file:, user:, task:, role:)
  output_user_info(file: file, user: user)
  output_task_role_info(file: file, task: task, role: role)
end

def output_task_role_info(file:, task:, role:)
  file.write("#{task[:name]}\t#{task[:tab]}\t")
  file.puts("#{role[:name]}\t#{role[:scope]}")
end

input_dir = ENV.fetch('DATA_INPUT_DIR', nil)
output_dir = ENV.fetch('DATA_OUTPUT_DIR', nil)
url = 'https://api-na.hosted.exlibrisgroup.com'
conn = api_conn(url)
api_key = ENV.fetch('ALMA_PROD_USER_API_KEY', nil)
### Use `DAS Reports for Review->User Audit->All Users With Roles Other Than Patron`
###   to get the list of users, and retrieve all user info via API
raw_users = {} # primary identifier is the key, API response is the value
CSV.open("#{input_dir}/users_roles_other_than_patron.csv", 'r', headers: true, encoding: 'bom|utf-8').each do |row|
  primary_id = row['Primary Identifier']
  next if raw_users[primary_id]

  raw_users[primary_id] = get_user(conn: conn, api_key: api_key, primary_identifier: primary_id)
end

### Parse the raw user info to only get the active roles
user_to_roles = {}
raw_users.each do |id, response|
  user_to_roles[id] = []
  response[:body]['user_role'].each do |role|
    next if role['status']['value'] == 'Inactive'
    next if expired_role?(role['expiry_date'])

    role_value = role['role_type']['desc']
    next if role_value == 'Patron'

    scope = role['scope']['desc']
    scope = nil if scope == 'Princeton University Library'
    parameters = role['parameter'].select { |parameter| parameter['type']['value'] == 'ServiceUnit' }
    parameters.delete_if { |parameter| parameter['value']['value'] == 'Cataloging' }
    user_to_roles[id] << { role: role_value, scope: scope, parameters: parameters }
  end
end

### Retrieve all primary identifiers from PeopleSoft that are associated with
###   active University affiliates, to show whether or not a user is active
client_id = ENV.fetch('PEOPLE_CLIENT_ID', nil)
client_secret = ENV.fetch('PEOPLE_CLIENT_SECRET', nil)
base_url = ENV.fetch('PEOPLE_BASE_URL', nil)
base_path = ENV.fetch('PEOPLE_BASE_PATH', nil)
oauth = OAuth.new(client_id: client_id,
                  client_secret: client_secret,
                  url: "#{base_url}/token")
oauth_response = oauth.response
all_active_primary_ids = Set.new
if oauth_response[:status] == 200
  people_conn = OitPeople.new(base_url: "#{base_url}/#{base_path}", token: oauth_response[:token])
  people = people_conn.report(eligible_flag: 'E')[:people]
  people.each do |person|
    all_active_primary_ids << person['EMPLID']
  end
end

### Create a mapping of roles to tasks from the Permissions Form Tasks spreadsheet
roles_to_tasks = {}
CSV.open("#{input_dir}/roles_to_tasks.csv", 'r', headers: true, encoding: 'bom|utf-8').each do |row|
  role = row['Role']
  task = row['Task Name']
  category = row['Category']
  tab = row['Task Tab']
  roles_to_tasks[role] ||= []
  roles_to_tasks[role] << { name: task, category: category, tab: tab }
end

peoplesoft_status = {}
user_to_roles.each_key do |user_id|
  peoplesoft_status[user_id] = all_active_primary_ids.include?(user_id) ? 'Active' : 'Inactive'
end

### Produce report that maps the roles assigned to users to the tasks;
### Produce a second report that shows which roles don't have tasks assigned
no_task_header_row = "PeopleSoft Status\tLast Name\tFirst Name\tFull Name\tPrimary ID\tRole\tScope"
report_header_row = "PeopleSoft Status\tLast Name\tFirst Name\tFull Name\tPrimary ID\tTask\tTask Tab\tRole\tScope"
File.open("#{output_dir}/user_roles_with_no_tasks.tsv", 'w') do |no_task|
  no_task.puts(no_task_header_row)
  File.open("#{output_dir}/user_roles_to_tasks.tsv", 'w') do |report|
    report.puts(report_header_row)
    user_to_roles.each do |user_id, roles|
      user = { user_id: user_id, last_name: raw_users[user_id][:body]['last_name'],
               first_name: raw_users[user_id][:body]['first_name'],
               peoplesoft_status: peoplesoft_status[user_id] }
      roles.each do |role|
        tasks = roles_to_tasks[role[:role]]
        if tasks.nil?
          output_no_task_roles(file: no_task, user: user, role: role)
        else
          tasks.each do |task|
            output_task_roles(file: report, user: user, role: role, task: task)
          end
        end
      end
    end
  end
end
