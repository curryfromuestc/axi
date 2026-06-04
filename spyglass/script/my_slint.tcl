# 获取当前脚本所在目录（./docs 或 ./spyglass/script）
set script_dir [file dirname [info script]]

# 获取项目根目录
set parent_dir [file dirname $script_dir]
if {[file tail $parent_dir] eq "spyglass"} {
    set proj_root [file dirname $parent_dir]
} else {
    set proj_root $parent_dir
}

# 创建 SpyGlass 运行目录
set log_dir [file join $proj_root log spyglass]
set spyglass_dir [file join $proj_root spyglass]
set project_dir [file join $spyglass_dir project]
set report_dir [file join $spyglass_dir reports]
file mkdir $log_dir
file mkdir $project_dir
file mkdir $report_dir

proc env_or_default {name default_value} {
    global env
    if {[info exists env($name)] && $env($name) ne ""} {
        return $env($name)
    }
    return $default_value
}

set filelist [env_or_default SPYGLASS_FILELIST [file join $proj_root rtl frontend_file.list]]
if {[file pathtype $filelist] ne "absolute"} {
    set filelist [file join $proj_root $filelist]
}

set goal [env_or_default SPYGLASS_GOAL "lint/lint_rtl"]
set project_name [env_or_default SPYGLASS_PROJECT "rtl_lint"]

# 新建项目到 ./spyglass/project 目录下
new_project [file join $project_dir $project_name] -force

# 启用自动保存设计查询数据
set_option auto_save yes
set_option enableSV yes

# 读取 RTL 文件列表
read_file -type sourcelist $filelist

# 设置顶层模块；未指定 TOP 时交给 SpyGlass 自动推导
set top_name [env_or_default SPYGLASS_TOP ""]
if {$top_name ne ""} {
    set_option top $top_name
}

# project lint waivers (with written rationale)
set waiver_file [file join $script_dir lint_waivers.tcl]
if {[file exists $waiver_file]} { source $waiver_file }

# 设置 Goal 并运行
current_goal $goal
run_goal

# 导出报告
write_report moresimple > [file join $report_dir "${project_name}.rpt"]

# 保存并退出
save_project
exit
